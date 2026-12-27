/*
 * Love Journal - a private journal + blog + real-time interaction platform for couples.
 * Copyright (C) 2026 Love Journal Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, version 3 of the License.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import { AppEnv } from '../app/AppEnv';
import { ServerSettings } from '../app/ServerSettings';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { Ids } from '../core/ChatCrypto';
import { Format } from '../core/Format';
import {
  CanvasArtwork,
  CanvasCollaborator,
  CanvasPage,
  CanvasSave,
  Stroke,
  StrokeDocument,
  StrokeSeg
} from '../core/Format';
import {
  StrokeBoard,
  StrokeBoardBridge
} from '../components/StrokeBoard';
import {
  LoveErrorBanner,
  LoveImage,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSecondaryButton,
  LoveSoftCard,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

interface StrokeFramePayload {
  segs?: StrokeSeg[];
}

interface UndoFramePayload {
  sid?: string;
}

interface SyncPayload {
  strokes?: Stroke[];
}

interface CursorPayload {
  x?: number;
  y?: number;
  leave?: boolean;
}

interface OutgoingCursorPayload {
  x: number;
  y: number;
  leave?: boolean;
}

const CANVAS_COLORS: string[] = ['#1E293B', '#EF4444', '#3B82F6', '#10B981', '#F59E0B'];
const CANVAS_SIZES: number[] = [4, 12, 26];
const FALLBACK_THUMB = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=';

@Entry
@Component
struct CanvasBoardPage {
  @State connected: boolean = false;
  @State message: string = '';
  @State displaySegments: StrokeSeg[] = [];
  @State brushColor: string = CANVAS_COLORS[0];
  @State brushSize: number = 12;
  @State eraser: boolean = false;
  @State partnerCursorX: number = -1;
  @State partnerCursorY: number = -1;
  @State saving: boolean = false;
  @State showSaveSheet: boolean = false;
  @State titleDraft: string = '';
  @State saveError: string = '';

  @State galleryVisible: boolean = false;
  @State galleryLoading: boolean = false;
  @State galleryItems: CanvasArtwork[] = [];
  @State galleryHasNext: boolean = false;
  @State galleryPage: number = 1;
  @State galleryError: string = '';

  @State viewing: CanvasArtwork | null = null;
  @State viewerLoading: boolean = false;
  @State viewerError: string = '';
  @State playbackSegments: StrokeSeg[] = [];
  @State playbackTotal: number = 0;

  private socket: CottageSocket | null = null;
  private strokes: Stroke[] = [];
  private localPendingSids: string[] = [];
  private bridge: StrokeBoardBridge = new StrokeBoardBridge();
  private lastCursorSentAt: number = 0;
  private playbackStrokes: Stroke[] = [];
  private playbackIndex: number = 0;
  private playbackTimer: number = -1;
  private messageTimer: number = -1;
  private viewerGeneration: number = 0;
  private cursorIdleTimer: number = -1;

  aboutToAppear(): void {
    this.connectSocket();
  }

  aboutToDisappear(): void {
    this.closeViewer();
    if (this.socket !== null) {
      const leave: OutgoingCursorPayload = { x: -1, y: -1, leave: true };
      this.socket.sendFrame('CURSOR', leave);
      this.socket.close();
      this.socket = null;
    }
    if (this.messageTimer !== -1) {
      clearTimeout(this.messageTimer);
      this.messageTimer = -1;
    }
    if (this.cursorIdleTimer !== -1) {
      clearTimeout(this.cursorIdleTimer);
      this.cursorIdleTimer = -1;
    }
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/canvas/ws'));
    socket.onOpen = () => {
      this.connected = true;
      socket.sendFrame('SYNC_REQUEST', null);
    };
    socket.onClose = (code: number) => {
      this.connected = false;
    };
    socket.onFrame = (frame: SocketFrame) => {
      this.handleFrame(frame);
    };
    socket.connect();
    this.socket = socket;
  }

  private canEdit(): boolean {
    const socket = this.socket;
    return this.connected && socket !== null && socket.isConnected();
  }

  private showMessage(text: string, durationMs: number = 3500): void {
    this.message = text;
    if (this.messageTimer !== -1) {
      clearTimeout(this.messageTimer);
    }
    this.messageTimer = setTimeout(() => {
      this.message = '';
      this.messageTimer = -1;
    }, durationMs);
  }

  private handleFrame(frame: SocketFrame): void {
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'STROKE') {
      const payload = frame.payload as StrokeFramePayload | null;
      if (payload !== null && payload.segs !== undefined && payload.segs.length > 0) {
        this.applySegs(payload.segs, false);
      }
      return;
    }
    if (type === 'UNDO') {
      const payload = frame.payload as UndoFramePayload | null;
      const sid = payload !== null && payload.sid !== undefined ? payload.sid : '';
      if (sid.length > 0) {
        this.strokes = this.strokes.filter((stroke: Stroke): boolean => stroke.sid !== sid);
        this.localPendingSids = this.localPendingSids.filter((pendingSid: string): boolean => pendingSid !== sid);
      } else if (this.strokes.length > 0) {
        const removed = this.strokes[this.strokes.length - 1];
        this.strokes.pop();
        this.localPendingSids = this.localPendingSids.filter((pendingSid: string): boolean => pendingSid !== removed.sid);
      }
      this.rebuildSegments();
      return;
    }
    if (type === 'CLEAR') {
      this.strokes = [];
      this.localPendingSids = [];
      this.displaySegments = [];
      return;
    }
    if (type === 'CURSOR') {
      const payload = frame.payload as CursorPayload | null;
      if (payload === null) {
        return;
      }
      if (payload.leave === true) {
        this.partnerCursorX = -1;
        this.partnerCursorY = -1;
      } else if (payload.x !== undefined && payload.y !== undefined) {
        this.partnerCursorX = payload.x;
        this.partnerCursorY = payload.y;
      }
      return;
    }
    if (type === 'SYNC_REQUEST') {
      if (this.strokes.length > 0 && this.socket !== null) {
        const payload: SyncPayload = { strokes: this.strokes };
        this.socket.sendFrame('SYNC', payload);
      }
      return;
    }
    if (type === 'SYNC') {
      const payload = frame.payload as SyncPayload | null;
      if (payload !== null && payload.strokes !== undefined) {
        this.mergeSync(payload.strokes);
      }
    }
  }

  private mergeSync(remote: Stroke[]): void {
    const remoteIds: string[] = [];
    const merged: Stroke[] = [];
    for (const stroke of remote) {
      remoteIds.push(stroke.sid);
      merged.push(stroke);
    }
    const existingIds: string[] = [];
    for (const local of this.strokes) {
      existingIds.push(local.sid);
      if (!this.localPendingSids.includes(local.sid)) {
        continue;
      }
      if (remoteIds.includes(local.sid)) {
        this.localPendingSids = this.localPendingSids.filter((sid: string): boolean => sid !== local.sid);
      } else {
        merged.push(local);
      }
    }
    this.localPendingSids = this.localPendingSids.filter((sid: string): boolean => existingIds.includes(sid));
    this.strokes = merged;
    this.rebuildSegments();
  }

  private applySegs(segs: StrokeSeg[], local: boolean): void {
    if (segs.length === 0) {
      return;
    }
    for (const seg of segs) {
      let found: Stroke | null = null;
      for (const stroke of this.strokes) {
        if (stroke.sid === seg.sid) {
          found = stroke;
          break;
        }
      }
      if (found !== null) {
        found.segs.push(seg);
      } else {
        const segsList: StrokeSeg[] = [seg];
        const created: Stroke = { sid: seg.sid, segs: segsList };
        this.strokes.push(created);
      }
      if (local && !this.localPendingSids.includes(seg.sid)) {
        this.localPendingSids.push(seg.sid);
      }
    }
    this.rebuildSegments();
  }

  private async handleLocalSegments(segs: StrokeSeg[]): Promise<boolean> {
    if (segs.length === 0) {
      return false;
    }
    const socket = this.socket;
    if (!this.canEdit() || socket === null) {
      return false;
    }
    const payload: StrokeFramePayload = { segs: segs };
    const sent = await socket.sendFrame('STROKE', payload);
    if (!sent) {
      this.showMessage('连接已断开，画笔未能发送');
      return false;
    }
    this.applySegs(segs, true);
    return true;
  }

  private handleLocalCursor(x: number, y: number, leave: boolean): void {
    if (this.cursorIdleTimer !== -1) {
      clearTimeout(this.cursorIdleTimer);
      this.cursorIdleTimer = -1;
    }
    if (this.socket === null) {
      return;
    }
    if (leave) {
      const payload: OutgoingCursorPayload = { x: -1, y: -1, leave: true };
      this.socket.sendFrame('CURSOR', payload);
      return;
    }
    const now = Date.now();
    if (now - this.lastCursorSentAt >= 40) {
      this.lastCursorSentAt = now;
      const payload: OutgoingCursorPayload = { x: x, y: y };
      this.socket.sendFrame('CURSOR', payload);
    }
    this.cursorIdleTimer = setTimeout(() => {
      this.cursorIdleTimer = -1;
      if (this.socket !== null) {
        const leavePayload: OutgoingCursorPayload = { x: -1, y: -1, leave: true };
        this.socket.sendFrame('CURSOR', leavePayload);
      }
    }, 2000);
  }

  private rebuildSegments(): void {
    const all: StrokeSeg[] = [];
    for (const stroke of this.strokes) {
      for (const seg of stroke.segs) {
        all.push(seg);
      }
    }
    this.displaySegments = all;
  }

  private async undo(): Promise<void> {
    if (this.strokes.length === 0) {
      return;
    }
    const socket = this.socket;
    if (!this.canEdit() || socket === null) {
      this.showMessage('连接已断开，暂时无法撤销');
      return;
    }
    const last = this.strokes[this.strokes.length - 1];
    const payload: UndoFramePayload = { sid: last.sid };
    const sent = await socket.sendFrame('UNDO', payload);
    if (!sent) {
      this.showMessage('连接已断开，撤销未发送');
      return;
    }
    this.strokes = this.strokes.filter((stroke: Stroke): boolean => stroke.sid !== last.sid);
    this.localPendingSids = this.localPendingSids.filter((sid: string): boolean => sid !== last.sid);
    this.rebuildSegments();
  }

  private async clearAll(): Promise<void> {
    const socket = this.socket;
    if (!this.canEdit() || socket === null) {
      this.showMessage('连接已断开，暂时无法清空画板');
      return;
    }
    const sent = await socket.sendFrame('CLEAR', null);
    if (!sent) {
      this.showMessage('连接已断开，清空未发送');
      return;
    }
    this.strokes = [];
    this.localPendingSids = [];
    this.displaySegments = [];
  }

  private openSaveSheet(): void {
    if (this.strokes.length === 0) {
      toast('画布还是空的，先画点什么吧');
      return;
    }
    this.titleDraft = '';
    this.saveError = '';
    this.showSaveSheet = true;
  }

  private async saveArtwork(): Promise<void> {
    if (this.strokes.length === 0) {
      this.saveError = '画布还是空的';
      return;
    }
    const document: StrokeDocument = {
      width: 960,
      height: 600,
      strokes: this.strokes
    };
    let thumb = this.bridge.exportDataUrl();
    if (thumb.length === 0) {
      thumb = FALLBACK_THUMB;
    } else if (!thumb.startsWith('data:')) {
      thumb = 'data:image/png;base64,' + thumb;
    }
    const title = this.titleDraft.trim();
    const payload: CanvasSave = {
      strokes_json: JSON.stringify(document),
      thumb_data_url: thumb,
      width: 960,
      height: 600,
      idempotency_key: Ids.next()
    };
    if (title.length > 0) {
      payload.title = title;
    }
    this.saving = true;
    this.saveError = '';
    try {
      await AppEnv.getInstance().api.post<CanvasArtwork>('/cottage/canvas/artworks', payload);
      this.showSaveSheet = false;
      this.showMessage('作品已保存到画廊');
      if (this.galleryVisible) {
        this.loadGallery(1, true);
      }
    } catch (error) {
      this.saveError = ApiError.describe(error as Object);
    } finally {
      this.saving = false;
    }
  }

  private openGallery(): void {
    this.galleryVisible = true;
    this.galleryError = '';
    this.loadGallery(1, true);
  }

  private async loadGallery(page: number, replace: boolean): Promise<void> {
    this.galleryLoading = true;
    try {
      const response = await AppEnv.getInstance().api.get<CanvasPage>('/cottage/canvas/artworks', [
        new QueryParam('page', `${page}`),
        new QueryParam('page_size', '30')
      ]);
      if (replace) {
        this.galleryItems = response.items;
      } else {
        const next = this.galleryItems.slice();
        for (const item of response.items) {
          if (!next.some((existing: CanvasArtwork): boolean => existing.caid === item.caid)) {
            next.push(item);
          }
        }
        this.galleryItems = next;
      }
      this.galleryPage = page;
      this.galleryHasNext = response.has_next;
      this.galleryError = '';
    } catch (error) {
      this.galleryError = ApiError.describe(error as Object);
    } finally {
      this.galleryLoading = false;
    }
  }

  private deleteArtwork(item: CanvasArtwork): void {
    confirmDialog('删除作品', `确定删除《${item.title !== null && item.title !== undefined && item.title.length > 0 ? item.title : '未命名'}》吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/canvas/artworks/${item.caid}`);
        this.galleryItems = this.galleryItems.filter((art: CanvasArtwork): boolean => art.caid !== item.caid);
        if (this.viewing !== null && this.viewing.caid === item.caid) {
          this.closeViewer();
        }
        this.showMessage('作品已删除');
      } catch (error) {
        this.galleryError = ApiError.describe(error as Object);
      }
    });
  }

  private stopPlayback(): void {
    if (this.playbackTimer !== -1) {
      clearInterval(this.playbackTimer);
      this.playbackTimer = -1;
    }
  }

  private closeViewer(): void {
    this.viewerGeneration += 1;
    this.stopPlayback();
    this.viewing = null;
    this.viewerLoading = false;
    this.viewerError = '';
    this.playbackStrokes = [];
    this.playbackSegments = [];
    this.playbackTotal = 0;
    this.playbackIndex = 0;
  }

  private async openViewer(item: CanvasArtwork): Promise<void> {
    this.viewerGeneration += 1;
    const generation = this.viewerGeneration;
    this.stopPlayback();
    this.viewing = item;
    this.viewerLoading = true;
    this.viewerError = '';
    this.playbackSegments = [];
    this.playbackStrokes = [];
    this.playbackTotal = 0;
    this.playbackIndex = 0;
    try {
      const detail = await AppEnv.getInstance().api.get<CanvasArtwork>(`/cottage/canvas/artworks/${item.caid}`);
      if (generation !== this.viewerGeneration || this.viewing === null) {
        return;
      }
      this.viewing = detail;
      this.parseAndPlay(detail);
    } catch (error) {
      if (generation === this.viewerGeneration && this.viewing !== null) {
        this.viewerError = ApiError.describe(error as Object);
      }
    } finally {
      if (generation === this.viewerGeneration) {
        this.viewerLoading = false;
      }
    }
  }

  private static normalizeStrokeSeg(raw: StrokeSeg): StrokeSeg | null {
    if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
      return null;
    }
    if (typeof raw.sid !== 'string' || raw.sid.length === 0) {
      return null;
    }
    if (typeof raw.x0 !== 'number' || !Number.isFinite(raw.x0) ||
      typeof raw.y0 !== 'number' || !Number.isFinite(raw.y0) ||
      typeof raw.x1 !== 'number' || !Number.isFinite(raw.x1) ||
      typeof raw.y1 !== 'number' || !Number.isFinite(raw.y1)) {
      return null;
    }
    if (typeof raw.color !== 'string' || raw.color.length === 0) {
      return null;
    }
    if (typeof raw.size !== 'number' || !Number.isFinite(raw.size) || raw.size <= 0) {
      return null;
    }
    if (raw.eraser !== undefined && typeof raw.eraser !== 'boolean') {
      return null;
    }
    const seg: StrokeSeg = {
      sid: raw.sid,
      x0: raw.x0,
      y0: raw.y0,
      x1: raw.x1,
      y1: raw.y1,
      color: raw.color,
      size: raw.size
    };
    if (raw.eraser === true) {
      seg.eraser = true;
    }
    return seg;
  }

  private clearPlayback(): void {
    this.stopPlayback();
    this.playbackStrokes = [];
    this.playbackTotal = 0;
    this.playbackSegments = [];
    this.playbackIndex = 0;
  }

  private parseAndPlay(detail: CanvasArtwork): void {
    const json = detail.strokes_json ?? '';
    if (json.length === 0) {
      this.viewerError = '作品没有笔画数据';
      return;
    }
    const strokes: Stroke[] = [];
    try {
      const document = JSON.parse(json) as StrokeDocument;
      if (document === null || typeof document !== 'object' || Array.isArray(document) ||
        !Array.isArray(document.strokes)) {
        this.viewerError = '作品笔画数据无效';
        this.clearPlayback();
        return;
      }
      for (const rawStroke of document.strokes) {
        if (rawStroke === null || typeof rawStroke !== 'object' || Array.isArray(rawStroke) ||
          !Array.isArray(rawStroke.segs)) {
          this.viewerError = '作品笔画数据无效';
          this.clearPlayback();
          return;
        }
        const segs: StrokeSeg[] = [];
        for (const rawSeg of rawStroke.segs) {
          const seg = CanvasBoardPage.normalizeStrokeSeg(rawSeg);
          if (seg !== null) {
            segs.push(seg);
          }
        }
        const stroke: Stroke = {
          sid: typeof rawStroke.sid === 'string' ? rawStroke.sid : '',
          segs: segs
        };
        strokes.push(stroke);
      }
    } catch (error) {
      this.viewerError = '笔画数据解析失败';
      this.clearPlayback();
      return;
    }
    this.playbackStrokes = strokes;
    this.playbackTotal = this.playbackStrokes.length;
    this.playbackIndex = 0;
    this.playbackSegments = [];
    if (this.playbackTotal === 0) {
      return;
    }
    const delay = Math.max(60, Math.min(280, Math.round(8000 / this.playbackTotal)));
    this.playbackTimer = setInterval(() => {
      this.playbackStep();
    }, delay);
  }

  private playbackStep(): void {
    if (this.playbackIndex >= this.playbackTotal) {
      this.stopPlayback();
      return;
    }
    const stroke = this.playbackStrokes[this.playbackIndex];
    const next = this.playbackSegments.slice();
    for (const seg of stroke.segs) {
      next.push(seg);
    }
    this.playbackSegments = next;
    this.playbackIndex += 1;
    if (this.playbackIndex >= this.playbackTotal) {
      this.stopPlayback();
    }
  }

  private replay(): void {
    this.stopPlayback();
    this.playbackSegments = [];
    this.playbackIndex = 0;
    if (this.playbackTotal === 0) {
      return;
    }
    const delay = Math.max(60, Math.min(280, Math.round(8000 / this.playbackTotal)));
    this.playbackTimer = setInterval(() => {
      this.playbackStep();
    }, delay);
  }

  private artworkTitle(item: CanvasArtwork): string {
    return item.title !== null && item.title !== undefined && item.title.length > 0 ? item.title : '未命名';
  }

  private collaboratorNames(item: CanvasArtwork): string {
    const names: string[] = [];
    for (const collaborator of item.collaborators) {
      names.push(collaborator.nickname);
    }
    return names.join('、');
  }

  @Builder
  private saveSheet() {
    ModalSheet({
      title: '保存协作画作',
      sheetHeight: '48%',
      onClose: () => {
        this.showSaveSheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('当前画布会保存到情侣画廊，双方都可以回放。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '作品标题（可选）',
          value: this.titleDraft,
          placeholder: '例如：周末的日落',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveErrorBanner({ message: this.saveError })
        LovePrimaryButton({
          title: '保存到画廊',
          loading: this.saving,
          onTap: () => {
            this.saveArtwork();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private gallerySheet() {
    ModalSheet({
      title: '画作画廊',
      sheetHeight: '88%',
      onClose: () => {
        this.galleryVisible = false;
      }
    }) {
      Column({ space: 10 }) {
        if (this.galleryError.length > 0) {
          LoveErrorBanner({ message: this.galleryError })
        }
        if (this.galleryLoading && this.galleryItems.length === 0) {
          LoveLoadingView()
        } else if (this.galleryItems.length === 0) {
          Text('画廊还是空的，保存第一幅作品吧。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        } else {
          ForEach(this.galleryItems, (item: CanvasArtwork) => {
            LoveSoftCard() {
              Row({ space: 10 }) {
                LoveImage({ path: item.thumb_data_url ?? '', imageRadius: 10 })
                  .width(96)
                  .height(60)
                Column({ space: 3 }) {
                  Text(this.artworkTitle(item))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`${item.stroke_count} 笔 · ${item.author_nickname}`)
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                  Text(Format.formatDate(Format.parseServerDate(item.updated_at) ?? Date.now()))
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.openViewer(item);
                })
                Text('删除')
                  .fontSize(12)
                  .fontColor($r('app.color.love_rose'))
                  .padding(4)
                  .onClick(() => {
                    this.deleteArtwork(item);
                  })
              }
              .width('100%')
            }
          }, (item: CanvasArtwork) => item.caid)
          if (this.galleryHasNext) {
            Button(this.galleryLoading ? '加载中…' : '加载更多', { type: ButtonType.Capsule })
              .fontSize(13)
              .fontColor($r('app.color.love_primary'))
              .backgroundColor(Color.Transparent)
              .border({ width: 1, color: $r('app.color.love_outline') })
              .height(36)
              .enabled(!this.galleryLoading)
              .onClick(() => {
                this.loadGallery(this.galleryPage + 1, false);
              })
          }
        }
      }
      .width('100%')
    }
  }

  @Builder
  private viewerSheet() {
    ModalSheet({
      title: this.viewing !== null ? this.artworkTitle(this.viewing) : '作品回放',
      sheetHeight: '88%',
      onClose: () => {
        this.closeViewer();
      }
    }) {
      Column({ space: 12 }) {
        if (this.viewerLoading) {
          LoveLoadingView({ text: '加载作品…' })
        } else if (this.viewerError.length > 0) {
          LoveErrorBanner({ message: this.viewerError })
        } else if (this.viewing !== null) {
          Column() {
            StrokeBoard({
              segments: this.playbackSegments,
              canPaint: false,
              readOnlyLabel: ''
            })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)

          LoveSoftCard() {
            Column({ space: 4 }) {
              Text(`作者：${this.viewing.author_nickname}`)
                .fontSize(13)
                .fontColor($r('app.color.love_text'))
                .width('100%')
              if (this.viewing.collaborators.length > 0) {
                Text(`协作者：${this.collaboratorNames(this.viewing)}`)
                  .fontSize(12)
                  .fontColor($r('app.color.love_secondary'))
                  .width('100%')
              }
              Text(`回放进度：${this.playbackIndex} / ${this.playbackTotal} 笔`)
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
            .width('100%')
          }
          Row({ space: 10 }) {
            LoveSecondaryButton({
              title: '重新播放',
              onTap: () => {
                this.replay();
              }
            })
              .layoutWeight(1)
            LovePrimaryButton({
              title: '删除作品',
              onTap: () => {
                if (this.viewing !== null) {
                  this.deleteArtwork(this.viewing);
                }
              }
            })
              .layoutWeight(1)
          }
          .width('100%')
        }
      }
      .width('100%')
    }
  }

  build() {
    Stack() {
      Column() {
        PageHeader({ title: '协作画板' })
        Scroll() {
          Column({ space: 12 }) {
            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(13)
                .fontColor($r('app.color.love_primary'))
                .width('100%')
                .padding(10)
                .backgroundColor('#1FB44A6F')
                .borderRadius(12)
            }
            LoveSoftCard() {
              Row({ space: 8 }) {
                Column()
                  .width(8)
                  .height(8)
                  .borderRadius(4)
                  .backgroundColor(this.connected ? $r('app.color.love_mint') : $r('app.color.love_outline'))
                Text(this.connected ? '已连接，和 Ta 一起画' : '连接中…')
                  .fontSize(13)
                  .fontColor($r('app.color.love_text'))
                  .layoutWeight(1)
                if (this.partnerCursorX >= 0) {
                  Text('Ta 正在画')
                    .fontSize(12)
                    .fontColor($r('app.color.love_rose'))
                }
              }
              .width('100%')
            }

            Column() {
              StrokeBoard({
                segments: this.displaySegments,
                canPaint: this.canEdit(),
                readOnlyLabel: this.canEdit() ? '' : '画板未连接，暂不可编辑',
                brushColor: this.brushColor,
                brushSize: this.brushSize,
                eraser: this.eraser,
                cursorX: this.partnerCursorX,
                cursorY: this.partnerCursorY,
                bridge: this.bridge,
                onBatch: (segs: StrokeSeg[]) => {
                  return this.handleLocalSegments(segs);
                },
                onCursor: (x: number, y: number, leave: boolean) => {
                  this.handleLocalCursor(x, y, leave);
                }
              })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)

            LoveSoftCard() {
              Column({ space: 10 }) {
                LoveSectionTitle({ text: '画笔' })
                Row({ space: 10 }) {
                  ForEach(CANVAS_COLORS, (color: string) => {
                    Column()
                      .width(26)
                      .height(26)
                      .borderRadius(13)
                      .backgroundColor(color)
                      .border({
                        width: !this.eraser && this.brushColor === color ? 3 : 1,
                        color: !this.eraser && this.brushColor === color ? $r('app.color.love_text') : $r('app.color.love_outline')
                      })
                      .onClick(() => {
                        this.brushColor = color;
                        this.eraser = false;
                      })
                  }, (color: string) => color)
                  Blank()
                  ForEach(CANVAS_SIZES, (size: number) => {
                    Column() {
                      Column()
                        .width(Math.max(6, size / 2))
                        .height(Math.max(6, size / 2))
                        .borderRadius(14)
                        .backgroundColor(this.brushSize === size && !this.eraser ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
                    }
                    .width(26)
                    .height(26)
                    .justifyContent(FlexAlign.Center)
                    .borderRadius(13)
                    .border({ width: this.brushSize === size && !this.eraser ? 2 : 1, color: $r('app.color.love_outline') })
                    .onClick(() => {
                      this.brushSize = size;
                      this.eraser = false;
                    })
                  }, (size: number) => `${size}`)
                }
                .width('100%')
                Row({ space: 8 }) {
                  Button(this.eraser ? '橡皮（开）' : '橡皮', { type: ButtonType.Capsule })
                    .fontSize(12)
                    .fontColor(this.eraser ? Color.White : $r('app.color.love_primary'))
                    .backgroundColor(this.eraser ? $r('app.color.love_primary') : Color.Transparent)
                    .border({ width: 1, color: $r('app.color.love_outline') })
                    .height(34)
                    .onClick(() => {
                      this.eraser = !this.eraser;
                    })
                  Button('撤销', { type: ButtonType.Capsule })
                    .fontSize(12)
                    .fontColor($r('app.color.love_primary'))
                    .backgroundColor(Color.Transparent)
                    .border({ width: 1, color: $r('app.color.love_outline') })
                    .height(34)
                    .enabled(this.canEdit())
                    .onClick(() => {
                      this.undo();
                    })
                  Button('清空', { type: ButtonType.Capsule })
                    .fontSize(12)
                    .fontColor($r('app.color.love_rose'))
                    .backgroundColor(Color.Transparent)
                    .border({ width: 1, color: $r('app.color.love_outline') })
                    .height(34)
                    .enabled(this.canEdit())
                    .onClick(() => {
                      confirmDialog('清空画板', '确定清空双方共享的画板吗？', () => {
                        this.clearAll();
                      });
                    })
                }
                .width('100%')
              }
              .width('100%')
            }

            Row({ space: 10 }) {
              LoveSecondaryButton({
                title: '画廊',
                icon: 'image',
                onTap: () => {
                  this.openGallery();
                }
              })
                .layoutWeight(1)
              LovePrimaryButton({
                title: '保存作品',
                onTap: () => {
                  this.openSaveSheet();
                }
              })
                .layoutWeight(1)
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')

      if (this.showSaveSheet) {
        this.saveSheet()
      }
      if (this.galleryVisible) {
        this.gallerySheet()
      }
      if (this.viewing !== null) {
        this.viewerSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
