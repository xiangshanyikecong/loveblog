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
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { StrokeBoard } from '../components/StrokeBoard';
import {
  DrawGuess,
  DrawState,
  Stroke,
  StrokeSeg
} from '../core/Format';
import {
  AppIcon,
  IconBadge,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

interface StrokeFramePayload {
  segs?: StrokeSeg[];
}

interface UndoFramePayload {
  sid?: string;
}

interface SyncPayload {
  strokes?: Stroke[];
}

interface YourWordPayload {
  word?: string;
}

interface GuessPayload {
  text: string;
}

interface GuessEventPayload {
  from_uid?: string;
  text?: string;
  correct?: boolean;
}

interface EmotePayload {
  emote: string;
}

interface EmoteEventPayload {
  emote?: string;
}

interface PresencePayload {
  uid?: string;
  online?: boolean;
}

interface PresenceSnapshotPayload {
  online?: string[];
}

interface ErrorPayload {
  message?: string;
}

class GuessView {
  key: string = '';
  uid: string = '';
  text: string = '';
  correct: boolean = false;
}

const DRAW_COLORS: string[] = ['#1E293B', '#EF4444', '#3B82F6', '#10B981', '#F59E0B'];
const DRAW_SIZES: number[] = [4, 12, 26];
const DRAW_EMOTES: string[] = ['🖌️', '🎨', '❤️', '😘', '😝', '👍', '🤝', '😭', '🎉', '🤔'];

@Entry
@Component
struct DrawGamePage {
  @State loading: boolean = true;
  @State error: string = '';
  @State banner: string = '';
  @State emoteText: string = '';
  @State connected: boolean = false;
  @State partnerOnline: boolean = false;
  @State phase: string = 'waiting';
  @State round: number = 0;
  @State totalRounds: number = 0;
  @State remainingSec: number = 0;
  @State myScore: number = 0;
  @State partnerScore: number = 0;
  @State drawerUid: string = '';
  @State wordMask: string = '';
  @State revealedWord: string = '';
  @State myWord: string = '';
  @State roundWinnerUid: string = '';
  @State displaySegments: StrokeSeg[] = [];
  @State guesses: GuessView[] = [];
  @State guessDraft: string = '';
  @State brushColor: string = DRAW_COLORS[0];
  @State brushSize: number = 12;
  @State eraser: boolean = false;

  private selfUid: string = '';
  private partnerUid: string = '';
  private socket: CottageSocket | null = null;
  private strokes: Stroke[] = [];
  private roundDeadlineMs: number = 0;
  private clockOffsetMs: number = 0;
  private lastRoundStartedMs: number = -1;
  private timeoutSent: boolean = false;
  private tickTimer: number = -1;
  private emoteTimer: number = -1;
  private bannerTimer: number = -1;
  private pendingPresenceOnline: string[] = [];
  private hasPendingPresence: boolean = false;
  private pendingPresenceEvents: Map<string, boolean> = new Map<string, boolean>();

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.connectSocket();
    this.tickTimer = setInterval(() => {
      this.tick();
    }, 250);
  }

  aboutToDisappear(): void {
    if (this.tickTimer !== -1) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
    if (this.emoteTimer !== -1) {
      clearTimeout(this.emoteTimer);
      this.emoteTimer = -1;
    }
    if (this.bannerTimer !== -1) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/draw/ws'));
    socket.onOpen = () => {
      this.connected = true;
      this.loading = false;
      this.error = '';
      socket.sendFrame('SYNC_REQUEST', null);
    };
    socket.onClose = (code: number) => {
      this.connected = false;
      if (code === 4401 || code === 4403) {
        this.loading = false;
        this.error = code === 4401 ? '登录状态已失效，请重新登录' : '没有权限访问该画板';
      }
    };
    socket.onFrame = (frame: SocketFrame) => {
      this.handleFrame(frame);
    };
    socket.connect();
    this.socket = socket;
  }

  private showBanner(text: string, durationMs: number = 5000): void {
    this.banner = text;
    if (this.bannerTimer !== -1) {
      clearTimeout(this.bannerTimer);
    }
    this.bannerTimer = setTimeout(() => {
      this.banner = '';
      this.bannerTimer = -1;
    }, durationMs);
  }

  private scoreFor(state: DrawState, uid: string): number {
    if (state.scores === null || state.scores === undefined || uid.length === 0) {
      return 0;
    }
    const value = state.scores[uid];
    return value !== undefined ? value : 0;
  }

  private resolvePartnerUid(state: DrawState): void {
    const aUid = state.a_uid ?? '';
    const bUid = state.b_uid ?? '';
    if (aUid === this.selfUid && bUid.length > 0) {
      this.partnerUid = bUid;
    } else if (bUid === this.selfUid && aUid.length > 0) {
      this.partnerUid = aUid;
    } else if (this.partnerUid.length === 0) {
      this.partnerUid = aUid !== this.selfUid && aUid.length > 0 ? aUid : bUid;
    }
    if (this.partnerUid.length > 0 && (this.hasPendingPresence || this.pendingPresenceEvents.size > 0)) {
      if (this.hasPendingPresence) {
        this.partnerOnline = this.pendingPresenceOnline.includes(this.partnerUid);
        this.pendingPresenceOnline = [];
        this.hasPendingPresence = false;
      }
      const pending = this.pendingPresenceEvents.get(this.partnerUid);
      if (pending !== undefined) {
        this.partnerOnline = pending;
      }
      this.pendingPresenceEvents.clear();
    }
  }

  private applyState(state: DrawState): void {
    this.loading = false;
    this.phase = state.phase;
    this.round = state.round !== null && state.round !== undefined ? state.round : 0;
    this.totalRounds = state.total_rounds !== null && state.total_rounds !== undefined ? state.total_rounds : 0;
    this.drawerUid = state.drawer_uid ?? '';
    this.wordMask = state.word_mask ?? '';
    this.revealedWord = state.revealed_word ?? '';
    this.roundWinnerUid = state.round_winner_uid ?? '';
    this.roundDeadlineMs = state.round_deadline_ms !== null && state.round_deadline_ms !== undefined ? state.round_deadline_ms : 0;
    if (state.server_ts_ms !== null && state.server_ts_ms !== undefined) {
      this.clockOffsetMs = state.server_ts_ms - Date.now();
    }
    this.resolvePartnerUid(state);
    this.myScore = this.scoreFor(state, this.selfUid);
    this.partnerScore = this.scoreFor(state, this.partnerUid);
    if (state.guesses !== null && state.guesses !== undefined) {
      const views: GuessView[] = [];
      for (const guess of state.guesses) {
        const view = new GuessView();
        view.key = `${guess.uid}-${guess.ts_ms}-${guess.text}`;
        view.uid = guess.uid;
        view.text = guess.text;
        view.correct = guess.correct;
        views.push(view);
      }
      this.guesses = views.slice(Math.max(0, views.length - 30));
    }
    const startedMs = state.round_started_ms !== null && state.round_started_ms !== undefined ? state.round_started_ms : 0;
    if (state.phase === 'waiting' || (this.lastRoundStartedMs !== -1 && startedMs !== this.lastRoundStartedMs)) {
      this.strokes = [];
      this.displaySegments = [];
      this.myWord = '';
      this.timeoutSent = false;
    } else if (this.lastRoundStartedMs === -1) {
      this.timeoutSent = false;
    }
    this.lastRoundStartedMs = startedMs;
    this.tick();
  }

  private appendGuess(uid: string, text: string, correct: boolean): void {
    const next = this.guesses.slice();
    for (let i = Math.max(0, next.length - 5); i < next.length; i++) {
      if (next[i].uid === uid && next[i].text === text && next[i].correct === correct) {
        return;
      }
    }
    const view = new GuessView();
    view.key = `${uid}-${Date.now()}-${text}`;
    view.uid = uid;
    view.text = text;
    view.correct = correct;
    next.push(view);
    this.guesses = next.slice(Math.max(0, next.length - 30));
  }

  private handleFrame(frame: SocketFrame): void {
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'STATE' || type === 'ROUND_END' || type === 'GAME_OVER') {
      if (frame.payload !== null) {
        this.applyState(frame.payload as DrawState);
      }
      return;
    }
    if (type === 'YOUR_WORD') {
      const payload = frame.payload as YourWordPayload | null;
      if (payload !== null && payload.word !== undefined) {
        this.myWord = payload.word;
      }
      return;
    }
    if (type === 'STROKE') {
      const payload = frame.payload as StrokeFramePayload | null;
      if (payload !== null && payload.segs !== undefined && payload.segs.length > 0) {
        this.applyRemoteSegs(payload.segs);
      }
      return;
    }
    if (type === 'UNDO') {
      const payload = frame.payload as UndoFramePayload | null;
      const sid = payload !== null && payload.sid !== undefined ? payload.sid : '';
      if (sid.length > 0) {
        this.strokes = this.strokes.filter((stroke: Stroke): boolean => stroke.sid !== sid);
      } else if (this.strokes.length > 0) {
        this.strokes.pop();
      }
      this.rebuildSegments();
      return;
    }
    if (type === 'CLEAR') {
      this.strokes = [];
      this.displaySegments = [];
      return;
    }
    if (type === 'SYNC_REQUEST') {
      if (this.isDrawer() && this.strokes.length > 0 && this.socket !== null) {
        const payload: SyncPayload = { strokes: this.strokes };
        this.socket.sendFrame('SYNC', payload);
      }
      return;
    }
    if (type === 'SYNC') {
      const payload = frame.payload as SyncPayload | null;
      if (payload !== null && payload.strokes !== undefined && !this.isDrawer()) {
        const remote: Stroke[] = [];
        for (const stroke of payload.strokes) {
          remote.push(stroke);
        }
        this.strokes = remote;
        this.rebuildSegments();
      }
      return;
    }
    if (type === 'GUESS') {
      const payload = frame.payload as GuessEventPayload | null;
      if (payload !== null && payload.text !== undefined) {
        this.appendGuess(payload.from_uid ?? '', payload.text, payload.correct === true);
      }
      return;
    }
    if (type === 'EMOTE') {
      const payload = frame.payload as EmoteEventPayload | null;
      if (payload !== null && payload.emote !== undefined) {
        this.emoteText = payload.emote;
        if (this.emoteTimer !== -1) {
          clearTimeout(this.emoteTimer);
        }
        this.emoteTimer = setTimeout(() => {
          this.emoteText = '';
          this.emoteTimer = -1;
        }, 4000);
      }
      return;
    }
    if (type === 'PRESENCE_SNAPSHOT') {
      const payload = frame.payload as PresenceSnapshotPayload | null;
      if (payload !== null && payload.online !== undefined) {
        if (this.partnerUid.length > 0) {
          this.partnerOnline = payload.online.includes(this.partnerUid);
        } else {
          this.pendingPresenceOnline = payload.online.slice();
          this.hasPendingPresence = true;
        }
      }
      return;
    }
    if (type === 'PRESENCE') {
      const payload = frame.payload as PresencePayload | null;
      if (payload !== null && payload.uid !== undefined && payload.online !== undefined) {
        if (this.partnerUid.length > 0) {
          if (payload.uid === this.partnerUid) {
            this.partnerOnline = payload.online === true;
          }
        } else {
          this.pendingPresenceEvents.set(payload.uid, payload.online === true);
        }
      }
      return;
    }
    if (type === 'ERROR') {
      const payload = frame.payload as ErrorPayload | null;
      if (payload !== null && payload.message !== undefined) {
        this.showBanner(payload.message, 5000);
        if (this.phase === 'drawing') {
          this.timeoutSent = false;
          this.roundDeadlineMs = Math.max(this.roundDeadlineMs, Date.now() + this.clockOffsetMs + 600);
        }
      }
    }
  }

  private applyRemoteSegs(segs: StrokeSeg[]): void {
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
    }
    this.rebuildSegments();
  }

  private async handleLocalSegments(segs: StrokeSeg[]): Promise<boolean> {
    if (!this.canPaint() || segs.length === 0) {
      return false;
    }
    const socket = this.socket;
    if (socket === null || !socket.isConnected()) {
      this.showBanner('连接已断开，画笔未能发送', 3000);
      return false;
    }
    const payload: StrokeFramePayload = { segs: segs };
    const sent = await socket.sendFrame('STROKE', payload);
    if (!sent) {
      this.showBanner('连接已断开，画笔未能发送', 3000);
      return false;
    }
    this.applyRemoteSegs(segs);
    return true;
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

  private isDrawer(): boolean {
    return this.drawerUid === this.selfUid && this.selfUid.length > 0;
  }

  private canPaint(): boolean {
    return this.phase === 'drawing' && this.isDrawer();
  }

  private tick(): void {
    if (this.phase !== 'drawing' || this.roundDeadlineMs <= 0) {
      if (this.remainingSec !== 0) {
        this.remainingSec = 0;
      }
      return;
    }
    const remaining = Math.max(0, Math.ceil((this.roundDeadlineMs - (Date.now() + this.clockOffsetMs)) / 1000));
    if (remaining !== this.remainingSec) {
      this.remainingSec = remaining;
    }
    if (remaining <= 0 && !this.timeoutSent && this.connected) {
      const socket = this.socket;
      if (socket !== null) {
        this.timeoutSent = true;
        socket.sendFrame('ROUND_TIMEOUT', null).then((sent: boolean) => {
          if (!sent && this.socket === socket) {
            this.timeoutSent = false;
          }
        }).catch(() => {
          if (this.socket === socket) {
            this.timeoutSent = false;
          }
        });
      }
    }
  }

  private sendStart(): void {
    if (this.socket !== null) {
      this.socket.sendFrame('NEW_GAME', null);
    }
  }

  private sendNextRound(): void {
    if (this.socket !== null) {
      this.socket.sendFrame('NEXT_ROUND', null);
    }
  }

  private endGame(): void {
    confirmDialog('结束游戏', '确定要结束本局游戏吗？', () => {
      if (this.socket !== null) {
        this.socket.sendFrame('END_GAME', null);
      }
    });
  }

  private async sendGuess(): Promise<void> {
    if (this.phase !== 'drawing' || this.isDrawer()) {
      return;
    }
    let text = this.guessDraft.trim();
    if (text.length === 0) {
      return;
    }
    if (text.length > 50) {
      text = text.slice(0, 50);
    }
    const socket = this.socket;
    if (socket === null || !socket.isConnected()) {
      this.showBanner('连接已断开，猜测未发送', 3000);
      return;
    }
    const draftAtSend = this.guessDraft;
    const payload: GuessPayload = { text: text };
    const sent = await socket.sendFrame('GUESS', payload);
    if (!sent) {
      this.showBanner('连接已断开，猜测未发送', 3000);
      return;
    }
    this.appendGuess(this.selfUid, text, false);
    if (this.guessDraft === draftAtSend) {
      this.guessDraft = '';
    }
  }

  private async undoStroke(): Promise<void> {
    if (!this.canPaint() || this.strokes.length === 0) {
      return;
    }
    const socket = this.socket;
    if (socket === null || !socket.isConnected()) {
      this.showBanner('连接已断开，撤销未发送', 3000);
      return;
    }
    const last = this.strokes[this.strokes.length - 1];
    const payload: UndoFramePayload = { sid: last.sid };
    const sent = await socket.sendFrame('UNDO', payload);
    if (!sent) {
      this.showBanner('连接已断开，撤销未发送', 3000);
      return;
    }
    this.strokes = this.strokes.filter((stroke: Stroke): boolean => stroke.sid !== last.sid);
    this.rebuildSegments();
  }

  private async clearBoard(): Promise<void> {
    if (!this.canPaint()) {
      return;
    }
    const socket = this.socket;
    if (socket === null || !socket.isConnected()) {
      this.showBanner('连接已断开，清空未发送', 3000);
      return;
    }
    const sent = await socket.sendFrame('CLEAR', null);
    if (!sent) {
      this.showBanner('连接已断开，清空未发送', 3000);
      return;
    }
    this.strokes = [];
    this.displaySegments = [];
  }

  private sendEmote(emote: string): void {
    const payload: EmotePayload = { emote: emote };
    if (this.socket !== null) {
      this.socket.sendFrame('EMOTE', payload);
    }
  }

  private roundWinnerText(): string {
    if (this.roundWinnerUid.length === 0) {
      return '无人猜中';
    }
    return this.roundWinnerUid === this.selfUid ? '你猜对了' : '对方猜对了';
  }

  private finalResultText(): string {
    if (this.myScore > this.partnerScore) {
      return '你赢了';
    }
    if (this.myScore < this.partnerScore) {
      return '对方赢了';
    }
    return '平局';
  }

  private spacedMask(): string {
    if (this.wordMask.length === 0) {
      return '_ _ _';
    }
    let out = '';
    for (let i = 0; i < this.wordMask.length; i++) {
      out += this.wordMask.charAt(i) + ' ';
    }
    return out.trim();
  }

  private visibleGuesses(): GuessView[] {
    const count = this.guesses.length;
    return count <= 12 ? this.guesses : this.guesses.slice(count - 12);
  }

  @Builder
  private scoreHeader() {
    LoveSoftCard() {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(this.isDrawer() ? '我是画手' : '我是猜词方')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
          Text(`${this.myScore} 分`)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_primary'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 4 }) {
          Text(`第 ${this.round} / ${this.totalRounds} 轮`)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
          if (this.phase === 'drawing') {
            Row({ space: 4 }) {
              AppIcon({
                name: 'timer',
                iconSize: 16,
                color: this.remainingSec <= 10 ? $r('app.color.love_rose') : $r('app.color.love_primary'),
                strokeWidth: 2
              })
              Text(`${this.remainingSec}s`)
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.remainingSec <= 10 ? $r('app.color.love_rose') : $r('app.color.love_primary'))
            }
            .alignItems(VerticalAlign.Center)
          } else {
            LovePill({ text: this.phaseLabel(), tone: 'lavender' })
          }
        }
        .alignItems(HorizontalAlign.Center)

        Column({ space: 3 }) {
          Row({ space: 4 }) {
            Text('Ta')
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            Column()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.partnerOnline ? $r('app.color.love_mint') : $r('app.color.love_outline'))
          }
          Text(`${this.partnerScore} 分`)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
        }
        .alignItems(HorizontalAlign.End)
        .layoutWeight(1)
      }
      .width('100%')
    }
  }

  private phaseLabel(): string {
    if (this.phase === 'waiting') return '等待开始';
    if (this.phase === 'drawing') return '作画中';
    if (this.phase === 'round_end') return '回合结束';
    if (this.phase === 'finished') return '对局结束';
    return this.phase;
  }

  @Builder
  private wordCard() {
    LoveSoftCard() {
      Column({ space: 8 }) {
        if (this.phase === 'waiting') {
          IconBadge({ name: 'palette', tone: 'lavender', boxSize: 56, iconSize: 28 })
          Text('等待开始新一局')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
          Text('双方轮流作画，另一人根据画板和字数提示猜词。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .textAlign(TextAlign.Center)
        } else if (this.phase === 'drawing') {
          if (this.isDrawer()) {
            Text('你的词')
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            Text(this.myWord.length > 0 ? this.myWord : '等待发词…')
              .fontSize(26)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_primary'))
            Text('不要写字或数字，用画表达它')
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          } else {
            Text('猜测词语')
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            Text(this.spacedMask())
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_primary'))
            Text(`共 ${this.wordMask.length} 个字`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          }
        } else if (this.phase === 'round_end') {
          Text('本回合答案')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
          Text(this.revealedWord.length > 0 ? this.revealedWord : '—')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_rose'))
          Row({ space: 6 }) {
            LovePill({ text: this.roundWinnerText(), tone: this.roundWinnerUid === this.selfUid ? 'mint' : 'secondary' })
          }
        } else if (this.phase === 'finished') {
          Text('对局结束')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
          Text(this.finalResultText())
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
          Text(`我的分 ${this.myScore} : 对方分 ${this.partnerScore}`)
            .fontSize(14)
            .fontColor($r('app.color.love_primary'))
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
  }

  @Builder
  private toolCard() {
    LoveSoftCard() {
      Column({ space: 10 }) {
        LoveSectionTitle({ text: '画笔' })
        Row({ space: 10 }) {
          ForEach(DRAW_COLORS, (color: string) => {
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
          ForEach(DRAW_SIZES, (size: number) => {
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
            .onClick(() => {
              this.undoStroke();
            })
          Button('清空', { type: ButtonType.Capsule })
            .fontSize(12)
            .fontColor($r('app.color.love_rose'))
            .backgroundColor(Color.Transparent)
            .border({ width: 1, color: $r('app.color.love_outline') })
            .height(34)
            .onClick(() => {
              this.clearBoard();
            })
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private emoteAndGuesses() {
    Column({ space: 10 }) {
      Scroll() {
        Row({ space: 8 }) {
          ForEach(DRAW_EMOTES, (emote: string) => {
            Stack() {
              AppIcon({ name: emote, iconSize: 20, color: $r('app.color.love_text'), strokeWidth: 1.8 })
            }
            .width(38)
            .height(38)
            .backgroundColor($r('app.color.love_surface'))
            .borderRadius(19)
            .border({ width: 1, color: $r('app.color.love_outline') })
            .accessibilityText(`发送表情 ${emote}`)
            .onClick(() => {
              this.sendEmote(emote);
            })
          }, (emote: string) => emote)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      if (this.guesses.length > 0) {
        LoveSoftCard() {
          Column({ space: 6 }) {
            LoveSectionTitle({ text: '猜词记录' })
            ForEach(this.visibleGuesses(), (guess: GuessView) => {
              Row({ space: 6 }) {
                LovePill({
                  text: guess.uid === this.selfUid ? '我' : 'Ta',
                  tone: guess.uid === this.selfUid ? 'primary' : 'lavender'
                })
                Text(guess.text)
                  .fontSize(14)
                  .fontColor($r('app.color.love_text'))
                  .layoutWeight(1)
                if (guess.correct) {
                  LovePill({ text: '猜对了', tone: 'mint' })
                }
              }
              .width('100%')
              .padding({ top: 3, bottom: 3 })
              .backgroundColor(guess.correct ? '#2456C8A5' : Color.Transparent)
              .borderRadius(8)
            }, (guess: GuessView) => guess.key)
          }
          .width('100%')
        }
      }
    }
    .width('100%')
  }

  build() {
    Column() {
      PageHeader({ title: '你画我猜' })
      Scroll() {
        Column({ space: 12 }) {
          if (this.banner.length > 0) {
            Text(this.banner)
              .fontSize(13)
              .fontColor($r('app.color.love_primary'))
              .width('100%')
              .padding(10)
              .backgroundColor('#1FB44A6F')
              .borderRadius(12)
          }
          if (this.emoteText.length > 0) {
            Row() {
              AppIcon({ name: this.emoteText, iconSize: 28, color: $r('app.color.love_primary'), strokeWidth: 1.8 })
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
          }
          if (this.loading) {
            LoveLoadingView({ text: '连接画板中…' })
          } else if (this.error.length > 0) {
            LoveErrorView({
              message: this.error,
              onRetry: () => {
                if (this.socket !== null) {
                  this.socket.close();
                  this.socket = null;
                }
                this.error = '';
                this.loading = true;
                this.connectSocket();
              }
            })
          } else {
            this.scoreHeader()
            this.wordCard()
            Column({ space: 6 }) {
              StrokeBoard({
                segments: this.displaySegments,
                canPaint: this.canPaint(),
                brushColor: this.brushColor,
                brushSize: this.brushSize,
                eraser: this.eraser,
                readOnlyLabel: this.phase !== 'drawing' ? '等待开始' : (!this.isDrawer() ? '只读 · 猜词中' : ''),
                onBatch: (segs: StrokeSeg[]) => {
                  return this.handleLocalSegments(segs);
                }
              })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)

            if (this.canPaint()) {
              this.toolCard()
            }
            if (this.phase === 'drawing' && !this.isDrawer()) {
              Row({ space: 8 }) {
                TextInput({ text: this.guessDraft, placeholder: '输入你猜的词…' })
                  .fontSize(14)
                  .fontColor($r('app.color.love_text'))
                  .placeholderColor($r('app.color.love_secondary'))
                  .backgroundColor($r('app.color.love_surface'))
                  .borderRadius(20)
                  .border({ width: 1, color: $r('app.color.love_outline') })
                  .height(42)
                  .layoutWeight(1)
                  .onChange((value: string) => {
                    this.guessDraft = value;
                  })
                Button('猜', { type: ButtonType.Capsule })
                  .fontSize(14)
                  .fontColor(Color.White)
                  .height(40)
                  .padding({ left: 18, right: 18 })
                  .backgroundColor($r('app.color.love_primary'))
                  .enabled(this.guessDraft.trim().length > 0)
                  .onClick(() => {
                    this.sendGuess();
                  })
              }
              .width('100%')
            }

            if (this.phase === 'round_end') {
              Row({ space: 10 }) {
                LoveSecondaryButton({
                  title: '结束游戏',
                  onTap: () => {
                    this.endGame();
                  }
                })
                  .layoutWeight(1)
                LovePrimaryButton({
                  title: '下一轮',
                  onTap: () => {
                    this.sendNextRound();
                  }
                })
                  .layoutWeight(1)
              }
              .width('100%')
            } else if (this.phase === 'drawing') {
              LoveSecondaryButton({
                title: '结束游戏',
                onTap: () => {
                  this.endGame();
                }
              })
            } else {
              LovePrimaryButton({
                title: this.phase === 'finished' ? '再来一局' : '开始游戏',
                onTap: () => {
                  this.sendStart();
                }
              })
            }
            this.emoteAndGuesses()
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
    .backgroundColor($r('app.color.love_background'))
  }
}
