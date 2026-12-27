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

import { fileIo } from '@kit.CoreFileKit';
import { AppEnv } from '../app/AppEnv';
import { ServerSettings } from '../app/ServerSettings';
import { ApiError } from '../core/Format';
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { AvPlayerEngine } from '../net/MediaService';
import { MediaService, PickedVideo } from '../net/MediaService';
import { Ids } from '../core/ChatCrypto';
import { Format } from '../core/Format';
import {
  WatchBookmarkPayload,
  WatchCurrent,
  WatchPartner,
  WatchSource,
  WatchSourceCreate,
  WatchSourceList,
  WatchSourcePatch,
  WatchState
} from '../core/Format';
import {
  AppIcon,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

interface PresencePayload {
  user_uid?: string;
  online?: boolean;
}

interface PositionPayload {
  position_ms: number;
}

interface LoadPayload {
  source_wsid: string;
  source_url: string;
  source_title: string;
  source_kind: string;
  position_ms: number;
}

class BookmarkChipView {
  bid: string = '';
  positionMs: number = 0;
  label: string = '';
  createdAtIso: string = '';
  createdByUid: string = '';
}

@Entry
@Component
struct WatchPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State connected: boolean = false;
  @State partnerOnline: boolean = false;
  @State partnersText: string = '';
  @State currentTitle: string = '';
  @State currentWsid: string = '';
  @State hasCurrent: boolean = false;
  @State paused: boolean = true;
  @State playing: boolean = false;
  @State ended: boolean = false;
  @State loadingSource: boolean = false;
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State sliderValue: number = 0;
  @State bookmarks: BookmarkChipView[] = [];
  @State bookmarkReady: boolean = false;
  @State bookmarkBusy: boolean = false;
  @State sources: WatchSource[] = [];
  @State sourcesError: string = '';
  @State uploading: boolean = false;

  @State showAddSheet: boolean = false;
  @State titleDraft: string = '';
  @State urlDraft: string = '';
  @State posterDraft: string = '';
  @State formError: string = '';
  @State savingSource: boolean = false;

  @State bookmarkDraft: string = '';
  @State showBookmarkSheet: boolean = false;

  private selfUid: string = '';
  private socket: CottageSocket | null = null;
  private engine: AvPlayerEngine = new AvPlayerEngine();
  private surfaceController: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private heartbeatTimer: number = -1;
  private retryTimer: number = -1;
  private stateRequestId: number = 0;
  private active: boolean = false;
  private mediaGeneration: number = 0;
  private currentKeyValue: string = '';
  private loadingKey: string = '';
  private loadingUrl: string = '';
  private loadingWsid: string = '';
  private preparedKey: string = '';
  private preparedUrl: string = '';
  private preparedWsid: string = '';
  private durationKey: string = '';
  private loadedUrl: string = '';
  private pendingSurfaceUrl: string = '';
  private currentFd: number = -1;
  private sliderDragging: boolean = false;
  private lastReportAt: number = 0;
  private lastCurrent: WatchCurrent | null = null;
  private lastCurrentReceivedAt: number = 0;
  private sourcesRequestId: number = 0;
  private sourcesRefreshing: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.setupEngine();
    this.connectSocket();
    this.heartbeatTimer = setInterval(() => {
      if (this.active && this.socket !== null) {
        this.socket.sendFrame('HEARTBEAT', null);
      }
    }, 20000);
    this.refreshAll();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.mediaGeneration += 1;
    this.stateRequestId += 1;
    this.loadingKey = '';
    this.loadingUrl = '';
    this.loadingWsid = '';
    this.preparedKey = '';
    this.preparedUrl = '';
    this.preparedWsid = '';
    this.pendingSurfaceUrl = '';
    this.loadedUrl = '';
    this.loadingSource = false;
    this.playing = false;
    if (this.heartbeatTimer !== -1) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = -1;
    }
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
    this.engine.release();
    this.closeCurrentFd();
  }

  private closeCurrentFd(): void {
    if (this.currentFd >= 0) {
      try {
        fileIo.closeSync(this.currentFd);
      } catch (error) {
        // Descriptor already closed.
      }
      this.currentFd = -1;
    }
  }

  private sourceKey(wsid: string, url: string): string {
    return `${wsid}\u0000${url}`;
  }

  private applyCurrentRate(rate: number): void {
    this.engine.setPlaybackRate(rate > 0 ? rate : 1);
  }

  private computeWatchTarget(current: WatchCurrent, receivedAt: number, key: string): number {
    const rate = current.rate > 0 ? current.rate : 1;
    const elapsed = current.paused ? 0 : Math.max(0, Date.now() - receivedAt);
    let target = current.position_ms + Math.round(elapsed * rate);
    if (this.durationKey === key && this.durationMs > 0 && target > this.durationMs) {
      target = this.durationMs;
    }
    return Math.max(0, target);
  }

  private setupEngine(): void {
    this.engine.onPrepared = (preparedDuration: number) => {
      if (!this.active) {
        return;
      }
      const key = this.loadingKey;
      if (key.length === 0 || key !== this.currentKeyValue) {
        return;
      }
      this.loadingSource = false;
      this.loadedUrl = this.loadingUrl;
      this.preparedKey = key;
      this.preparedUrl = this.loadingUrl;
      this.preparedWsid = this.loadingWsid;
      this.loadingKey = '';
      this.loadingUrl = '';
      this.loadingWsid = '';
      if (preparedDuration > 0) {
        this.durationMs = preparedDuration;
        this.durationKey = key;
      }
      const current = this.lastCurrent;
      let target = Math.max(0, this.positionMs);
      let shouldPlay = false;
      if (current !== null && this.currentKeyValue === key) {
        target = this.computeWatchTarget(current, this.lastCurrentReceivedAt, key);
        shouldPlay = !current.paused;
        this.paused = current.paused;
        this.applyCurrentRate(current.rate);
      } else if (this.durationKey === key && this.durationMs > 0 && target > this.durationMs) {
        target = this.durationMs;
      }
      this.positionMs = target;
      if (!this.sliderDragging) {
        this.sliderValue = target;
      }
      this.ended = false;
      this.engine.seek(target);
      if (shouldPlay) {
        this.engine.play();
        this.playing = true;
      } else {
        this.engine.pause();
        this.playing = false;
      }
    };
    this.engine.onTime = (ms: number) => {
      if (!this.active) {
        return;
      }
      if (this.preparedKey.length === 0 || this.preparedKey !== this.currentKeyValue) {
        return;
      }
      this.positionMs = ms;
      if (!this.sliderDragging) {
        this.sliderValue = ms;
      }
      this.reportProgress(ms, this.preparedWsid);
    };
    this.engine.onCompleted = () => {
      if (!this.active || this.preparedKey.length === 0 || this.preparedKey !== this.currentKeyValue) {
        return;
      }
      this.playing = false;
      this.ended = true;
    };
    this.engine.onError = () => {
      if (!this.active) {
        return;
      }
      this.playing = false;
      this.ended = false;
      this.loadingSource = false;
      this.loadedUrl = '';
      this.preparedKey = '';
      this.preparedUrl = '';
      this.preparedWsid = '';
      this.loadingKey = '';
      this.loadingUrl = '';
      this.loadingWsid = '';
      this.mediaGeneration += 1;
      if (this.hasCurrent) {
        this.message = '视频播放失败，正在重试…';
        this.scheduleResync();
      }
    };
  }

  private scheduleResync(): void {
    if (this.retryTimer !== -1) {
      return;
    }
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      if (this.active) {
        this.loadState();
      }
    }, 2500);
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/watch/ws'));
    socket.onOpen = () => {
      if (!this.active) {
        return;
      }
      this.connected = true;
      this.loadState();
    };
    socket.onClose = (code: number) => {
      if (this.active) {
        this.connected = false;
      }
    };
    socket.onFrame = (frame: SocketFrame) => {
      if (!this.active) {
        return;
      }
      this.handleFrame(frame);
    };
    socket.connect();
    this.socket = socket;
  }

  private async refreshAll(): Promise<void> {
    await this.loadState();
    await this.loadSources();
    if (this.active) {
      this.loading = false;
    }
  }

  private handleFrame(frame: SocketFrame): void {
    if (!this.active) {
      return;
    }
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'PRESENCE') {
      const payload = frame.payload as PresencePayload | null;
      if (payload === null) {
        return;
      }
      if (payload.user_uid !== undefined && payload.user_uid !== this.selfUid) {
        this.partnerOnline = payload.online === true;
      }
      return;
    }
    if (type === 'ROOM_CLEARED') {
      this.message = '房间已清空，片源已被移除';
      this.clearCurrent();
      this.loadSources();
      return;
    }
    if (type === 'LOAD' || type === 'PLAY' || type === 'PAUSE' || type === 'SEEK' || type === 'RATE') {
      // 同账号其他设备也会发出这些事件，origin_uid 不能区分本连接。
      // applyCurrent() 只同步本地播放器，不发送操作帧，因此不会形成回环。
      this.loadState();
    }
  }

  private async loadState(): Promise<void> {
    if (!this.active) {
      return;
    }
    this.stateRequestId += 1;
    const requestId = this.stateRequestId;
    try {
      const state = await AppEnv.getInstance().api.get<WatchState>('/cottage/watch/state');
      const receivedAt = Date.now();
      if (!this.active || requestId !== this.stateRequestId) {
        return;
      }
      this.applyPartners(state.partners);
      if (state.current === null || state.current === undefined || state.current.source_url === null ||
        state.current.source_url === undefined || state.current.source_url.length === 0) {
        this.clearCurrent();
      } else {
        this.applyCurrent(state.current, receivedAt);
      }
      this.error = '';
    } catch (loadError) {
      if (this.active && requestId === this.stateRequestId) {
        this.error = ApiError.describe(loadError as Object);
      }
    }
  }

  private applyPartners(partners: WatchPartner[]): void {
    let partnerOnline = false;
    const names: string[] = [];
    for (const partner of partners) {
      if (partner.user_uid === this.selfUid) {
        continue;
      }
      names.push(partner.nickname);
      if (partner.online) {
        partnerOnline = true;
      }
    }
    this.partnerOnline = partnerOnline;
    this.partnersText = names.length > 0 ? names.join('、') : '等待对方加入';
  }

  private clearCurrent(): void {
    this.mediaGeneration += 1;
    this.stateRequestId += 1;
    this.hasCurrent = false;
    this.currentTitle = '';
    this.currentWsid = '';
    this.currentKeyValue = '';
    this.paused = true;
    this.playing = false;
    this.ended = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.durationKey = '';
    this.sliderValue = 0;
    this.bookmarks = [];
    this.bookmarkReady = false;
    this.lastCurrent = null;
    this.lastCurrentReceivedAt = 0;
    this.lastReportAt = 0;
    this.loadedUrl = '';
    this.pendingSurfaceUrl = '';
    this.loadingKey = '';
    this.loadingUrl = '';
    this.loadingWsid = '';
    this.preparedKey = '';
    this.preparedUrl = '';
    this.preparedWsid = '';
    this.loadingSource = false;
    this.engine.pause();
    const fd = this.currentFd;
    this.currentFd = -1;
    this.engine.release().then(() => {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (error) {
          // Descriptor already closed.
        }
      }
    }).catch(() => {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (error) {
          // Descriptor already closed.
        }
      }
    });
  }

  private applyCurrent(current: WatchCurrent, serverReceivedAt: number = Date.now()): void {
    if (!this.active) {
      return;
    }
    const url = current.source_url ?? '';
    if (url.length === 0) {
      return;
    }
    const wsid = current.source_wsid ?? '';
    const key = this.sourceKey(wsid, url);
    const previousWsid = this.currentWsid;
    this.lastCurrent = current;
    this.lastCurrentReceivedAt = serverReceivedAt;
    this.hasCurrent = true;
    this.currentTitle = current.source_title ?? '';
    this.currentWsid = wsid;
    this.currentKeyValue = key;
    this.paused = current.paused;
    this.applyCurrentRate(current.rate);
    const target = this.computeWatchTarget(current, serverReceivedAt, key);
    this.positionMs = target;
    if (!this.sliderDragging) {
      this.sliderValue = target;
    }
    if (wsid !== previousWsid) {
      this.bookmarks = [];
      this.bookmarkReady = false;
      this.lastReportAt = 0;
    }
    this.ensureCurrentSource();
    if (this.loadingKey.length > 0 && key === this.loadingKey) {
      return;
    }
    if (this.preparedKey.length > 0 && key === this.preparedKey) {
      if (current.paused) {
        this.engine.pause();
        this.playing = false;
        this.ended = false;
        if (Math.abs(this.engine.currentPositionMs() - target) > 800) {
          this.engine.seek(target);
        }
      } else {
        const drift = Math.abs(this.engine.currentPositionMs() - target);
        if (drift > 1500 || !this.engine.isPlaying()) {
          this.engine.seek(target);
        }
        if (!this.engine.isPlaying()) {
          this.engine.play();
        }
        this.playing = true;
        this.ended = false;
      }
      return;
    }
    this.beginSourceLoad(key, url, wsid);
  }

  private beginSourceLoad(key: string, url: string, wsid: string): void {
    this.mediaGeneration += 1;
    const generation = this.mediaGeneration;
    this.loadingKey = key;
    this.loadingUrl = url;
    this.loadingWsid = wsid;
    this.preparedKey = '';
    this.preparedUrl = '';
    this.preparedWsid = '';
    this.loadedUrl = '';
    this.playing = false;
    this.ended = false;
    this.loadingSource = false;
    if (this.durationKey !== key) {
      this.durationMs = 0;
      this.durationKey = '';
    }
    this.engine.pause();
    this.engine.release();
    if (this.surfaceId.length === 0) {
      this.pendingSurfaceUrl = url;
      return;
    }
    this.pendingSurfaceUrl = '';
    this.startMediaLoad(url, wsid, key, generation);
  }

  private async startMediaLoad(url: string, wsid: string, key: string, generation: number): Promise<void> {
    if (!this.active || generation !== this.mediaGeneration || this.loadingKey !== key) {
      return;
    }
    this.loadingSource = true;
    if (this.isDirectRemote(url)) {
      try {
        await this.engine.loadUrl(url, this.surfaceId);
      } catch (error) {
        if (this.active && generation === this.mediaGeneration && this.loadingKey === key) {
          this.failMediaLoad(generation, key, '无法加载视频文件，请稍后重试');
        }
      }
      return;
    }
    const absolute = ServerSettings.mediaUrl(url);
    let localPath: string | null = null;
    try {
      localPath = await MediaService.cacheRemoteFile(absolute, this.isServerMediaUrl(absolute));
    } catch (error) {
      localPath = null;
    }
    if (!this.active || generation !== this.mediaGeneration || this.loadingKey !== key) {
      return;
    }
    if (localPath === null || localPath.length === 0) {
      this.failMediaLoad(generation, key, '无法加载视频文件，请稍后重试');
      return;
    }
    let openedFd = -1;
    try {
      const file = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
      openedFd = file.fd;
      let fileSize = 0;
      try {
        fileSize = fileIo.statSync(file.fd).size;
      } catch (statError) {
        fileIo.closeSync(file.fd);
        openedFd = -1;
        throw new Error('无法读取视频文件信息');
      }
      if (!this.active || generation !== this.mediaGeneration || this.loadingKey !== key) {
        fileIo.closeSync(file.fd);
        openedFd = -1;
        return;
      }
      const oldFd = this.currentFd;
      this.currentFd = file.fd;
      openedFd = -1;
      try {
        await this.engine.loadFileDescriptor(file.fd, fileSize, this.surfaceId);
      } catch (loadError) {
        if (this.currentFd === file.fd) {
          this.currentFd = oldFd;
        } else if (oldFd >= 0 && oldFd !== file.fd) {
          try {
            fileIo.closeSync(oldFd);
          } catch (closeError) {
            // Old descriptor already closed.
          }
        }
        try {
          fileIo.closeSync(file.fd);
        } catch (closeError) {
          // Already closed.
        }
        if (this.active && generation === this.mediaGeneration && this.loadingKey === key) {
          this.failMediaLoad(generation, key, '无法打开视频文件');
        }
        return;
      }
      if (!this.active || generation !== this.mediaGeneration || this.loadingKey !== key) {
        if (this.currentFd === file.fd) {
          this.currentFd = oldFd;
        } else if (oldFd >= 0 && oldFd !== file.fd) {
          try {
            fileIo.closeSync(oldFd);
          } catch (closeError) {
            // Old descriptor already closed.
          }
        }
        try {
          fileIo.closeSync(file.fd);
        } catch (closeError) {
          // Already closed.
        }
        return;
      }
      if (oldFd >= 0 && oldFd !== file.fd) {
        setTimeout(() => {
          try {
            fileIo.closeSync(oldFd);
          } catch (error) {
            // Old descriptor already closed.
          }
        }, 1000);
      }
    } catch (error) {
      if (openedFd >= 0) {
        try {
          fileIo.closeSync(openedFd);
        } catch (closeError) {
          // Already closed.
        }
      }
      if (this.active && generation === this.mediaGeneration && this.loadingKey === key) {
        this.failMediaLoad(generation, key, '无法打开视频文件');
      }
    }
  }

  private failMediaLoad(generation: number, key: string, message: string): void {
    if (!this.active || generation !== this.mediaGeneration || this.loadingKey !== key) {
      return;
    }
    this.loadingSource = false;
    this.loadingKey = '';
    this.loadingUrl = '';
    this.loadingWsid = '';
    this.preparedKey = '';
    this.preparedUrl = '';
    this.preparedWsid = '';
    this.loadedUrl = '';
    this.playing = false;
    this.ended = false;
    this.message = message;
  }

  private isServerMediaUrl(absolute: string): boolean {
    const base = ServerSettings.mediaBase;
    if (base.length === 0) {
      return false;
    }
    return absolute === base || absolute.startsWith(base + '/');
  }

  private isDirectRemote(url: string): boolean {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return false;
    }
    return !this.isServerMediaUrl(url);
  }

  private async loadSources(): Promise<void> {
    if (!this.active) {
      return;
    }
    this.sourcesRequestId += 1;
    const requestId = this.sourcesRequestId;
    this.sourcesRefreshing = true;
    try {
      const list = await AppEnv.getInstance().api.get<WatchSourceList>('/cottage/watch/sources');
      if (!this.active || requestId !== this.sourcesRequestId) {
        return;
      }
      this.sources = list.items;
      this.sourcesError = '';
      this.syncBookmarks();
    } catch (error) {
      if (this.active && requestId === this.sourcesRequestId) {
        this.sourcesError = ApiError.describe(error as Object);
        this.syncBookmarks();
      }
    } finally {
      if (requestId === this.sourcesRequestId) {
        this.sourcesRefreshing = false;
      }
    }
  }

  private ensureCurrentSource(): void {
    if (this.currentWsid.length === 0) {
      this.bookmarks = [];
      this.bookmarkReady = false;
      return;
    }
    if (this.currentSource() !== null) {
      this.syncBookmarks();
      return;
    }
    this.bookmarks = [];
    this.bookmarkReady = false;
    if (!this.sourcesRefreshing) {
      this.loadSources();
    }
  }

  private currentSource(): WatchSource | null {
    if (this.currentWsid.length === 0) {
      return null;
    }
    for (const source of this.sources) {
      if (source.wsid === this.currentWsid) {
        return source;
      }
    }
    return null;
  }

  private applyUpdatedSource(updated: WatchSource): void {
    const next: WatchSource[] = [];
    let replaced = false;
    for (const item of this.sources) {
      if (item.wsid === updated.wsid) {
        next.push(updated);
        replaced = true;
      } else {
        next.push(item);
      }
    }
    if (!replaced) {
      next.unshift(updated);
    }
    this.sources = next;
    this.syncBookmarks();
  }

  private syncBookmarks(): void {
    const source = this.currentSource();
    if (source === null) {
      this.bookmarks = [];
      this.bookmarkReady = false;
      return;
    }
    const chips: BookmarkChipView[] = [];
    for (const bookmark of source.bookmarks) {
      const chip = new BookmarkChipView();
      chip.bid = bookmark.bid;
      chip.positionMs = bookmark.position_ms;
      chip.label = bookmark.label;
      chip.createdAtIso = bookmark.created_at;
      chip.createdByUid = bookmark.created_by_uid;
      chips.push(chip);
    }
    chips.sort((a: BookmarkChipView, b: BookmarkChipView): number => a.positionMs - b.positionMs);
    this.bookmarks = chips;
    this.bookmarkReady = true;
  }

  private reportProgress(ms: number, wsid: string): void {
    if (wsid.length === 0 || ms <= 0 || wsid !== this.currentWsid) {
      return;
    }
    if (this.preparedKey.length === 0 || this.preparedKey !== this.currentKeyValue ||
      this.preparedWsid !== wsid) {
      return;
    }
    const now = Date.now();
    if (now - this.lastReportAt < 5000) {
      return;
    }
    this.lastReportAt = now;
    const patch: WatchSourcePatch = { last_position_ms: Math.round(ms) };
    AppEnv.getInstance().api.patch<WatchSource>(
      `/cottage/watch/sources/${wsid}`, patch
    ).then((updated: WatchSource) => {
      const next: WatchSource[] = [];
      for (const item of this.sources) {
        if (item.wsid !== wsid) {
          next.push(item);
          continue;
        }
        next.push({
          wsid: item.wsid,
          title: item.title,
          kind: item.kind,
          url: item.url,
          poster_url: item.poster_url,
          size_bytes: item.size_bytes,
          author_uid: item.author_uid,
          author_nickname: item.author_nickname,
          created_at: item.created_at,
          last_position_ms: updated.last_position_ms,
          last_viewed_at: updated.last_viewed_at,
          bookmarks: item.bookmarks
        });
      }
      this.sources = next;
    }).catch(() => {
      // Position reporting is best effort.
    });
  }

  private sendPlayPause(): void {
    if (!this.hasCurrent) {
      return;
    }
    const ready = this.preparedKey.length > 0 && this.preparedKey === this.currentKeyValue;
    if (this.paused || this.ended) {
      const restart = this.ended;
      const pos = restart ? 0
        : (ready && this.engine.isPlaying() ? this.engine.currentPositionMs() : this.positionMs);
      const payload: PositionPayload = { position_ms: Math.round(pos) };
      if (this.socket !== null) {
        this.socket.sendFrame('PLAY', payload);
      }
      if (ready) {
        this.engine.seek(pos);
        this.engine.play();
      }
      if (restart) {
        this.positionMs = 0;
        if (!this.sliderDragging) {
          this.sliderValue = 0;
        }
      }
      this.ended = false;
      this.playing = true;
      this.paused = false;
      setTimeout(() => {
        this.loadState();
      }, 300);
    } else {
      const pos = ready && this.engine.isPlaying() ? this.engine.currentPositionMs() : this.positionMs;
      const payload: PositionPayload = { position_ms: Math.round(pos) };
      if (this.socket !== null) {
        this.socket.sendFrame('PAUSE', payload);
      }
      this.engine.pause();
      this.playing = false;
      this.paused = true;
      this.lastReportAt = 0;
      this.reportProgress(pos, this.preparedWsid);
      setTimeout(() => {
        this.loadState();
      }, 300);
    }
  }

  private seekTo(targetMs: number): void {
    if (!this.hasCurrent) {
      return;
    }
    const upper = this.durationKey === this.currentKeyValue && this.durationMs > 0
      ? this.durationMs : targetMs;
    const clamped = Math.max(0, Math.min(targetMs, upper));
    this.positionMs = clamped;
    this.sliderValue = clamped;
    if (this.preparedKey.length > 0 && this.preparedKey === this.currentKeyValue) {
      this.engine.seek(clamped);
    }
    const payload: PositionPayload = { position_ms: Math.round(clamped) };
    if (this.socket !== null) {
      this.socket.sendFrame('SEEK', payload);
    }
    setTimeout(() => {
      this.loadState();
    }, 300);
  }

  private loadLibrarySource(source: WatchSource): void {
    const resume = source.last_position_ms !== null && source.last_position_ms !== undefined &&
      source.last_position_ms > 0 ? Math.round(source.last_position_ms) : 0;
    const payload: LoadPayload = {
      source_wsid: source.wsid,
      source_url: source.url,
      source_title: source.title,
      source_kind: source.kind,
      position_ms: resume
    };
    if (this.socket !== null) {
      this.socket.sendFrame('LOAD', payload);
    }
    this.message = `正在载入《${source.title}》`;
    setTimeout(() => {
      this.loadState();
    }, 350);
  }

  private async invite(): Promise<void> {
    try {
      await AppEnv.getInstance().api.postVoid('/cottage/watch/invite');
      this.message = '已邀请对方一起看';
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    }
  }

  private openAddSheet(): void {
    this.titleDraft = '';
    this.urlDraft = '';
    this.posterDraft = '';
    this.formError = '';
    this.showAddSheet = true;
  }

  private async saveSource(): Promise<void> {
    const title = this.titleDraft.trim();
    const url = this.urlDraft.trim();
    if (title.length === 0 || url.length === 0) {
      this.formError = '请填写标题与片源地址';
      return;
    }
    const body: WatchSourceCreate = { title: title, url: url };
    const poster = this.posterDraft.trim();
    if (poster.length > 0) {
      body.poster_url = poster;
    }
    this.savingSource = true;
    this.formError = '';
    try {
      await AppEnv.getInstance().api.post<WatchSource>('/cottage/watch/sources', body);
      this.showAddSheet = false;
      this.message = '片源已添加';
      await this.loadSources();
    } catch (error) {
      this.formError = ApiError.describe(error as Object);
    } finally {
      this.savingSource = false;
    }
  }

  private async pickVideo(): Promise<void> {
    if (this.uploading) {
      return;
    }
    const picked: PickedVideo | null = await MediaService.pickVideo();
    if (picked === null) {
      return;
    }
    this.uploading = true;
    this.message = '正在上传视频…';
    try {
      await MediaService.uploadVideo(picked);
      this.message = '视频已上传';
      await this.loadSources();
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.uploading = false;
    }
  }

  private deleteSource(source: WatchSource): void {
    confirmDialog('删除片源', `确定删除《${source.title}》吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/watch/sources/${source.wsid}`);
        if (this.currentWsid === source.wsid) {
          this.clearCurrent();
        }
        this.message = '片源已删除';
        await this.loadSources();
        await this.loadState();
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private bookmarkPayloads(extra: BookmarkChipView | null): WatchBookmarkPayload[] {
    const out: WatchBookmarkPayload[] = [];
    for (const chip of this.bookmarks) {
      out.push({
        bid: chip.bid,
        position_ms: chip.positionMs,
        label: chip.label,
        created_at: chip.createdAtIso,
        created_by_uid: chip.createdByUid
      });
    }
    if (extra !== null) {
      out.push({
        bid: extra.bid,
        position_ms: extra.positionMs,
        label: extra.label,
        created_at: extra.createdAtIso,
        created_by_uid: extra.createdByUid
      });
    }
    return out;
  }

  private openBookmarkSheet(): void {
    if (!this.hasCurrent || this.currentWsid.length === 0) {
      toast('先播放一个片源再添加书签');
      return;
    }
    if (!this.bookmarkReady || this.currentSource() === null) {
      toast('正在同步片库，请稍后重试');
      return;
    }
    this.bookmarkDraft = '';
    this.showBookmarkSheet = true;
  }

  private async addBookmark(): Promise<void> {
    if (this.bookmarkBusy) {
      toast('书签正在同步，请稍后重试');
      return;
    }
    if (this.currentWsid.length === 0 || this.bookmarks.length >= 200) {
      toast('书签数量已达上限');
      return;
    }
    if (!this.bookmarkReady || this.currentSource() === null) {
      toast('正在同步片库，请稍后重试');
      return;
    }
    const position = Math.round(this.engine.isPlaying() ? this.engine.currentPositionMs() : this.positionMs);
    if (position <= 0) {
      toast('播放开始后才能添加书签');
      return;
    }
    const label = this.bookmarkDraft.trim().length > 0 ? this.bookmarkDraft.trim() : `书签 ${Format.formatHMS(position)}`;
    const chip = new BookmarkChipView();
    chip.bid = Ids.next();
    chip.positionMs = position;
    chip.label = label;
    chip.createdAtIso = new Date().toISOString();
    chip.createdByUid = this.selfUid;
    const wsid = this.currentWsid;
    const body: WatchBookmarkPayload = {
      bid: chip.bid,
      position_ms: chip.positionMs,
      label: chip.label,
      created_at: chip.createdAtIso,
      created_by_uid: chip.createdByUid
    };
    const optimistic = this.bookmarks.slice();
    optimistic.push(chip);
    optimistic.sort((a: BookmarkChipView, b: BookmarkChipView): number => a.positionMs - b.positionMs);
    this.bookmarks = optimistic;
    this.showBookmarkSheet = false;
    this.bookmarkBusy = true;
    try {
      const updated = await AppEnv.getInstance().api.post<WatchSource>(
        `/cottage/watch/sources/${wsid}/bookmarks`, body
      );
      this.applyUpdatedSource(updated);
      await this.loadSources();
      toast('书签已保存');
    } catch (error) {
      toast(ApiError.describe(error as Object));
      await this.loadSources();
    } finally {
      this.bookmarkBusy = false;
    }
  }

  private async deleteBookmark(chip: BookmarkChipView): Promise<void> {
    if (this.bookmarkBusy) {
      toast('书签正在同步，请稍后重试');
      return;
    }
    if (this.currentWsid.length === 0) {
      return;
    }
    if (!this.bookmarkReady || this.currentSource() === null) {
      toast('正在同步片库，请稍后重试');
      return;
    }
    const wsid = this.currentWsid;
    this.bookmarkBusy = true;
    try {
      const updated = await AppEnv.getInstance().api.del<WatchSource>(
        `/cottage/watch/sources/${wsid}/bookmarks/${chip.bid}`
      );
      this.applyUpdatedSource(updated);
      await this.loadSources();
    } catch (error) {
      toast(ApiError.describe(error as Object));
      await this.loadSources();
    } finally {
      this.bookmarkBusy = false;
    }
  }

  @Builder
  private addSheet() {
    ModalSheet({
      title: '添加片源链接',
      sheetHeight: '66%',
      onClose: () => {
        this.showAddSheet = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '标题',
          value: this.titleDraft,
          placeholder: '片源标题',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '视频地址',
          value: this.urlDraft,
          placeholder: 'https://…/video.mp4 或 .m3u8',
          onChange: (value: string) => {
            this.urlDraft = value;
          }
        })
        LoveTextField({
          label: '海报地址（可选）',
          value: this.posterDraft,
          placeholder: 'https://…/poster.jpg',
          onChange: (value: string) => {
            this.posterDraft = value;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: '添加',
          loading: this.savingSource,
          onTap: () => {
            this.saveSource();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private bookmarkSheet() {
    ModalSheet({
      title: '添加书签',
      sheetHeight: '42%',
      onClose: () => {
        this.showBookmarkSheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text(`当前位置：${Format.formatHMS(this.positionMs)}`)
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '书签名称（可选）',
          value: this.bookmarkDraft,
          placeholder: '例如：最精彩的一幕',
          onChange: (value: string) => {
            this.bookmarkDraft = value;
          }
        })
        LovePrimaryButton({
          title: '保存书签',
          loading: this.bookmarkBusy,
          onTap: () => {
            this.addBookmark();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private videoSurface() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({ id: 'watchVideo', type: XComponentType.SURFACE, controller: this.surfaceController })
        .width('100%')
        .height('100%')
        .onLoad(() => {
          this.surfaceId = this.surfaceController.getXComponentSurfaceId();
          if (this.pendingSurfaceUrl.length > 0 && this.loadingKey.length > 0) {
            const url = this.loadingUrl.length > 0 ? this.loadingUrl : this.pendingSurfaceUrl;
            const wsid = this.loadingWsid;
            const key = this.loadingKey;
            this.pendingSurfaceUrl = '';
            this.startMediaLoad(url, wsid, key, this.mediaGeneration);
          } else if (this.hasCurrent && this.lastCurrent !== null) {
            this.applyCurrent(this.lastCurrent, this.lastCurrentReceivedAt);
          }
        })
      if (!this.hasCurrent) {
        Column({ space: 8 }) {
          AppIcon({ name: 'tv', iconSize: 38, color: '#B3FFFFFF', strokeWidth: 1.6 })
          Text('选择片源开始一起看')
            .fontSize(14)
            .fontColor('#CCFFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#171114')
      }
      if (this.loadingSource) {
        Column({ space: 6 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(Color.White)
          Text('加载视频中…')
            .fontSize(12)
            .fontColor('#D9FFFFFF')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#66000000')
      }
    }
    .width('100%')
    .aspectRatio(16 / 9)
    .borderRadius(16)
    .clip(true)
    .backgroundColor('#171114')
  }

  @Builder
  private controlRow() {
    Column({ space: 8 }) {
      Slider({
        value: this.sliderValue,
        min: 0,
        max: this.durationMs > 0 ? this.durationMs : 1,
        step: 1000,
        style: SliderStyle.OutSet
      })
        .selectedColor($r('app.color.love_primary'))
        .trackColor($r('app.color.love_outline'))
        .blockColor($r('app.color.love_primary'))
        .enabled(this.hasCurrent)
        .onChange((value: number, mode: SliderChangeMode) => {
          this.sliderValue = value;
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.sliderDragging = true;
          } else {
            this.sliderDragging = false;
            this.seekTo(value);
          }
        })
      Row({ space: 8 }) {
        Text(`${Format.formatHMS(this.positionMs)} / ${Format.formatHMS(this.durationMs)}`)
          .fontSize(11)
          .fontColor($r('app.color.love_secondary'))
          .layoutWeight(1)
        Button(this.playing ? '暂停' : (this.ended ? '重播' : '播放'), { type: ButtonType.Capsule })
          .fontSize(13)
          .fontColor(Color.White)
          .height(38)
          .backgroundColor($r('app.color.love_primary'))
          .enabled(this.hasCurrent)
          .onClick(() => {
            this.sendPlayPause();
          })
        Button('-10s', { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(36)
          .backgroundColor(Color.Transparent)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .enabled(this.hasCurrent)
          .onClick(() => {
            this.seekTo(this.positionMs - 10000);
          })
        Button('+10s', { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(36)
          .backgroundColor(Color.Transparent)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .enabled(this.hasCurrent)
          .onClick(() => {
            this.seekTo(this.positionMs + 10000);
          })
        Stack() {
          AppIcon({ name: 'mail', iconSize: 19, color: $r('app.color.love_text'), strokeWidth: 1.9 })
        }
        .width(38)
        .height(36)
        .accessibilityText('邀请对方')
        .onClick(() => {
          this.invite();
        })
      }
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  private bookmarkSection() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.currentTitle.length > 0 ? `正在看：${this.currentTitle}` : '尚未选择片源')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Button(`书签 ${this.bookmarks.length}`, { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(32)
          .backgroundColor('#1FB44A6F')
          .enabled(this.hasCurrent && this.bookmarkReady && !this.bookmarkBusy)
          .onClick(() => {
            this.openBookmarkSheet();
          })
      }
      .width('100%')
      if (this.bookmarks.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.bookmarks, (chip: BookmarkChipView) => {
            Row({ space: 4 }) {
              Text(`${chip.label} · ${Format.formatHMS(chip.positionMs)}`)
                .fontSize(12)
                .fontColor($r('app.color.love_primary'))
                .onClick(() => {
                  this.seekTo(chip.positionMs);
                })
              Stack() {
                AppIcon({ name: 'close', iconSize: 10, color: $r('app.color.love_secondary'), strokeWidth: 2.2 })
              }
              .padding(4)
              .enabled(!this.bookmarkBusy)
              .accessibilityText('删除书签')
              .onClick(() => {
                this.deleteBookmark(chip);
              })
            }
            .padding({ left: 10, right: 4, top: 5, bottom: 5 })
            .margin({ right: 6, bottom: 6 })
            .backgroundColor('#1FB44A6F')
            .borderRadius(14)
          }, (chip: BookmarkChipView) => chip.bid)
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  private sourceLibrary() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        LoveSectionTitle({ text: '共享片库' })
        Blank()
        Button(this.uploading ? '上传中…' : '上传视频', { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(32)
          .backgroundColor('#1FB44A6F')
          .enabled(!this.uploading)
          .onClick(() => {
            this.pickVideo();
          })
        Button('添加链接', { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(32)
          .backgroundColor('#1FB44A6F')
          .onClick(() => {
            this.openAddSheet();
          })
      }
      .width('100%')
      if (this.sources.length === 0 && this.sourcesError.length > 0) {
        LoveErrorBanner({ message: this.sourcesError })
        Button('重试加载片库', { type: ButtonType.Capsule })
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
          .height(32)
          .backgroundColor('#1FB44A6F')
          .onClick(() => {
            this.loadSources();
          })
      } else if (this.sources.length === 0) {
        Text('片库为空，上传视频或添加链接开始一起看。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
      } else {
        if (this.sourcesError.length > 0) {
          LoveErrorBanner({ message: this.sourcesError })
        }
        ForEach(this.sources, (source: WatchSource) => {
          LoveSoftCard() {
            Row({ space: 8 }) {
              Column({ space: 5 }) {
                Row({ space: 6 }) {
                  Text(source.title)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (source.wsid === this.currentWsid) {
                    LovePill({ text: '正在播放', tone: 'mint' })
                  }
                  LovePill({ text: source.kind === 'upload' ? '上传' : '链接', tone: 'lavender' })
                }
                .width('100%')
                Text(`${source.last_position_ms !== null && source.last_position_ms !== undefined ? '上次看到 ' + Format.formatHMS(source.last_position_ms) : '尚未播放'} · ${source.bookmarks.length} 个书签`)
                  .fontSize(11)
                  .fontColor($r('app.color.love_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .onClick(() => {
                this.loadLibrarySource(source);
              })
              Text('删除')
                .fontSize(12)
                .fontColor($r('app.color.love_rose'))
                .padding(6)
                .onClick(() => {
                  this.deleteSource(source);
                })
            }
            .width('100%')
          }
        }, (source: WatchSource) => source.wsid)
      }
    }
    .width('100%')
  }

  build() {
    Stack() {
      Column() {
        PageHeader({ title: '一起看' })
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
            LoveErrorBanner({ message: this.error })
            if (this.loading) {
              LoveLoadingView()
            } else if (this.error.length > 0 && this.sources.length === 0) {
              LoveErrorView({
                message: this.error,
                onRetry: () => {
                  this.refreshAll();
                }
              })
            } else {
              Row({ space: 6 }) {
                Column()
                  .width(8)
                  .height(8)
                  .borderRadius(4)
                  .backgroundColor(this.connected && this.partnerOnline ? $r('app.color.love_mint') : (this.connected ? $r('app.color.love_peach') : $r('app.color.love_outline')))
                Text(this.connected ? (this.partnerOnline ? '已连接 · 对方在线' : '已连接 · 等待对方') : '连接中…')
                  .fontSize(12)
                  .fontColor($r('app.color.love_secondary'))
                if (this.partnersText.length > 0) {
                  Text(`(${this.partnersText})`)
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }
              .width('100%')

              this.videoSurface()
              this.controlRow()
              this.bookmarkSection()
              Divider().color($r('app.color.love_outline'))
              this.sourceLibrary()
            }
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

      if (this.showAddSheet) {
        this.addSheet()
      }
      if (this.showBookmarkSheet) {
        this.bookmarkSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
