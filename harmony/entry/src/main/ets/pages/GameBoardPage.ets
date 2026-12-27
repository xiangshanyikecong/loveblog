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
import { AppNav } from '../app/SessionStore';
import { ServerSettings } from '../app/ServerSettings';
import { ApiError } from '../core/Format';
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { GameBoardParam } from '../core/Format';
import {
  GamePlayer,
  GameState
} from '../core/Format';
import {
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSoftCard,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

interface MovePayload {
  x: number;
  y: number;
}

interface UndoRespondPayload {
  accept: boolean;
}

interface EmotePayload {
  emote: string;
}

interface PresencePayload {
  uid?: string;
  online?: boolean;
}

interface PresenceSnapshotPayload {
  online?: string[];
}

interface UndoResultPayload {
  accepted?: boolean;
}

interface EmoteEventPayload {
  emote?: string;
  from_nickname?: string;
}

interface ErrorEventPayload {
  message?: string;
}

const BOARD_SIZE = 320;
const EMOTES: string[] = ['❤️', '😘', '😝', '👍', '🤝', '😭', '🎉', '🤔'];
const LINK_PALETTE: string[] = [
  '#FFD6E0', '#FFE4C7', '#FFF3B0', '#D8F3DC', '#C7F0EB', '#CDE7FF', '#D9D2FF', '#EAD1FF',
  '#F7C6D9', '#F5D6B8', '#E9E0A8', '#BDE5CB', '#B5DFE0', '#BDD8F2', '#CBC5F5', '#DEC3EF'
];

@Entry
@Component
struct GameBoardPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State banner: string = '';
  @State emoteText: string = '';
  @State connected: boolean = false;
  @State snapshot: GameState | null = null;
  @State players: GamePlayer[] = [];
  @State incomingUndo: boolean = false;

  private game: string = 'gomoku';
  private selfUid: string = '';
  private socket: CottageSocket | null = null;
  private pendingOnline: string[] = [];
  private hasPendingOnline: boolean = false;
  private pendingOnlineEvents: Map<string, boolean> = new Map<string, boolean>();
  private canvasReady: boolean = false;
  private emoteTimer: number = -1;
  private bannerTimer: number = -1;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as GameBoardParam;
      if (params.game !== undefined && params.game.length > 0) {
        this.game = params.game;
      }
    }
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.connectSocket();
    this.loadState();
  }

  aboutToDisappear(): void {
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
    if (this.emoteTimer !== -1) {
      clearTimeout(this.emoteTimer);
      this.emoteTimer = -1;
    }
    if (this.bannerTimer !== -1) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl(`/cottage/games/${this.game}/ws`));
    socket.onOpen = () => {
      this.connected = true;
      this.loadState();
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

  private async loadState(): Promise<void> {
    if (this.snapshot === null) {
      this.loading = true;
    }
    try {
      const state = await AppEnv.getInstance().api.get<GameState>(`/cottage/games/${this.game}/state`);
      this.applySnapshot(state);
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private snapshotSeq(state: GameState | null): number | null {
    if (state === null || state.seq === null || state.seq === undefined) {
      return null;
    }
    return state.seq;
  }

  private colorForUid(uid: string): string | null {
    const state = this.snapshot;
    if (state === null || uid.length === 0) {
      return null;
    }
    if (state.black_uid === uid) {
      return 'black';
    }
    if (state.white_uid === uid) {
      return 'white';
    }
    return null;
  }

  private mergePlayers(incoming: GamePlayer[]): void {
    const next: GamePlayer[] = [];
    for (const player of incoming) {
      const copy: GamePlayer = {
        uid: player.uid,
        nickname: player.nickname,
        color: this.colorForUid(player.uid),
        online: player.online
      };
      next.push(copy);
    }
    if (this.hasPendingOnline) {
      for (const player of next) {
        player.online = this.pendingOnline.includes(player.uid);
      }
      this.pendingOnline = [];
      this.hasPendingOnline = false;
    }
    if (this.pendingOnlineEvents.size > 0) {
      for (const player of next) {
        const pending = this.pendingOnlineEvents.get(player.uid);
        if (pending !== undefined) {
          player.online = pending;
        }
      }
      this.pendingOnlineEvents.clear();
    }
    this.players = next;
  }

  private refreshPlayerColors(): void {
    if (this.players.length === 0) {
      return;
    }
    const next: GamePlayer[] = [];
    for (const player of this.players) {
      const copy: GamePlayer = {
        uid: player.uid,
        nickname: player.nickname,
        color: this.colorForUid(player.uid),
        online: player.online
      };
      next.push(copy);
    }
    this.players = next;
  }

  private applySnapshot(state: GameState): void {
    const hasPlayers = state.players !== undefined && state.players !== null && state.players.length > 0;
    const currentSeq = this.snapshotSeq(this.snapshot);
    const incomingSeq = this.snapshotSeq(state);
    if (currentSeq !== null && incomingSeq !== null && incomingSeq < currentSeq) {
      // 旧棋盘快照不能覆盖新状态，但玩家资料独立合并。
      if (hasPlayers && state.players !== undefined && state.players !== null) {
        this.mergePlayers(state.players);
      }
      return;
    }
    this.snapshot = state;
    if (hasPlayers && state.players !== undefined && state.players !== null) {
      this.mergePlayers(state.players);
    } else {
      this.refreshPlayerColors();
    }
    const undoRequester = state.undo_request_by ?? '';
    this.incomingUndo = undoRequester.length > 0 && undoRequester !== this.selfUid;
    this.drawBoard();
  }

  private updatePlayerOnline(uid: string, online: boolean): void {
    if (this.players.length === 0) {
      this.pendingOnlineEvents.set(uid, online);
      return;
    }
    let matched = false;
    const next: GamePlayer[] = [];
    for (const player of this.players) {
      if (player.uid === uid) {
        matched = true;
      }
      const copy: GamePlayer = {
        uid: player.uid,
        nickname: player.nickname,
        color: player.color,
        online: player.uid === uid ? online : player.online
      };
      next.push(copy);
    }
    if (!matched) {
      this.pendingOnlineEvents.set(uid, online);
      return;
    }
    this.players = next;
  }

  private applyPresenceSnapshot(online: string[]): void {
    if (this.players.length === 0) {
      this.pendingOnline = online.slice();
      this.hasPendingOnline = true;
      return;
    }
    const next: GamePlayer[] = [];
    for (const player of this.players) {
      const copy: GamePlayer = {
        uid: player.uid,
        nickname: player.nickname,
        color: player.color,
        online: online.includes(player.uid)
      };
      next.push(copy);
    }
    this.players = next;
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

  private handleFrame(frame: SocketFrame): void {
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'STATE' || type === 'GAME_OVER') {
      if (frame.payload !== null) {
        this.applySnapshot(frame.payload as GameState);
      }
      return;
    }
    if (type === 'PRESENCE') {
      const payload = frame.payload as PresencePayload | null;
      if (payload !== null && payload.uid !== undefined && payload.online !== undefined) {
        this.updatePlayerOnline(payload.uid, payload.online);
      }
      return;
    }
    if (type === 'PRESENCE_SNAPSHOT') {
      const payload = frame.payload as PresenceSnapshotPayload | null;
      if (payload !== null && payload.online !== undefined) {
        this.applyPresenceSnapshot(payload.online);
      }
      return;
    }
    if (type === 'UNDO_REQUEST') {
      this.incomingUndo = true;
      return;
    }
    if (type === 'UNDO_RESULT') {
      const payload = frame.payload as UndoResultPayload | null;
      if (payload !== null && payload.accepted === true) {
        this.showBanner('对方同意悔棋', 3000);
      } else {
        this.showBanner('对方拒绝悔棋', 3000);
      }
      return;
    }
    if (type === 'EMOTE') {
      const payload = frame.payload as EmoteEventPayload | null;
      if (payload !== null) {
        const from = payload.from_nickname ?? '对方';
        const emote = payload.emote ?? '';
        this.emoteText = `${from}：${emote}`;
        if (this.emoteTimer !== -1) {
          clearTimeout(this.emoteTimer);
        }
        this.emoteTimer = setTimeout(() => {
          this.emoteText = '';
          this.emoteTimer = -1;
        }, 2400);
      }
      return;
    }
    if (type === 'ERROR') {
      const payload = frame.payload as ErrorEventPayload | null;
      if (payload !== null && payload.message !== undefined) {
        this.showBanner(payload.message, 5000);
      }
    }
  }

  private gameTitle(): string {
    if (this.game === 'gomoku') return '五子棋';
    if (this.game === 'tictactoe') return '井字棋';
    if (this.game === 'reversi') return '黑白棋';
    if (this.game === 'memory') return '记忆翻牌';
    if (this.game === 'linklink') return '连连看';
    return this.game;
  }

  private gameEmoji(): string {
    if (this.game === 'gomoku') return '⚫';
    if (this.game === 'tictactoe') return '❌';
    if (this.game === 'reversi') return '🔵';
    if (this.game === 'memory') return '🃏';
    if (this.game === 'linklink') return '🧩';
    return '🎮';
  }

  private cols(): number {
    const state = this.snapshot;
    if (state !== null && state.cols !== null && state.cols !== undefined && state.cols > 0) {
      return state.cols;
    }
    if (state !== null && state.size !== null && state.size !== undefined && state.size > 0 &&
      this.game !== 'linklink') {
      return state.size;
    }
    if (this.game === 'gomoku') return 15;
    if (this.game === 'tictactoe') return 3;
    if (this.game === 'reversi') return 8;
    if (this.game === 'memory') return 4;
    if (this.game === 'linklink') return 8;
    return 8;
  }

  private rows(): number {
    const state = this.snapshot;
    if (state !== null && state.rows !== null && state.rows !== undefined && state.rows > 0) {
      return state.rows;
    }
    if (state !== null && state.size !== null && state.size !== undefined && state.size > 0 &&
      this.game !== 'linklink') {
      return state.size;
    }
    if (this.game === 'gomoku') return 15;
    if (this.game === 'tictactoe') return 3;
    if (this.game === 'reversi') return 8;
    if (this.game === 'memory') return 4;
    if (this.game === 'linklink') return 6;
    return 8;
  }

  private phase(): string {
    const state = this.snapshot;
    if (state === null || state.phase === null || state.phase === undefined) {
      return 'waiting';
    }
    return state.phase;
  }

  private myColor(): string {
    const state = this.snapshot;
    if (state !== null && this.selfUid.length > 0) {
      if (state.black_uid === this.selfUid) return 'black';
      if (state.white_uid === this.selfUid) return 'white';
    }
    for (const player of this.players) {
      if (player.uid === this.selfUid && player.color !== null && player.color !== undefined) {
        return player.color;
      }
    }
    return '';
  }

  private playerFor(color: string): GamePlayer {
    const state = this.snapshot;
    if (state !== null) {
      const uid = color === 'black' ? (state.black_uid ?? '') : (state.white_uid ?? '');
      if (uid.length > 0) {
        for (const player of this.players) {
          if (player.uid === uid) {
            return player;
          }
        }
      }
      const fallback: GamePlayer = {
        uid: uid,
        nickname: color === 'black' ? '黑方' : '白方',
        color: color,
        online: false
      };
      return fallback;
    }
    for (const player of this.players) {
      if (player.color === color) {
        return player;
      }
    }
    const emptyFallback: GamePlayer = {
      uid: '',
      nickname: color === 'black' ? '黑方' : '白方',
      color: color,
      online: false
    };
    return emptyFallback;
  }

  private canMove(): boolean {
    const state = this.snapshot;
    if (state === null || !this.connected) {
      return false;
    }
    return state.phase === 'playing' && state.turn_uid === this.selfUid;
  }

  private statusLine(): string {
    if (!this.connected) {
      return '连接中…';
    }
    const state = this.snapshot;
    if (state === null) {
      return '加载中…';
    }
    if (state.phase === 'waiting') {
      return '等待对方加入对局';
    }
    if (state.phase === 'finished') {
      return '对局结束';
    }
    if (state.turn_uid === this.selfUid) {
      return '轮到你了';
    }
    return '等待对方落子';
  }

  private resultText(): string {
    const state = this.snapshot;
    if (state === null) {
      return '';
    }
    if (state.winner === 'draw') {
      return '平局';
    }
    if (state.winner === 'black' || state.winner === 'white') {
      return state.winner === this.myColor() ? '你赢了' : '对方赢了';
    }
    return '对局结束';
  }

  private endReasonLabel(): string {
    const state = this.snapshot;
    const reason = state !== null ? state.end_reason : '';
    if (reason === 'five') return '五子连珠';
    if (reason === 'draw') return '平局';
    if (reason === 'count') return '计数胜出';
    if (reason === 'surrender') return '认输';
    if (reason === 'score') return '比分胜出';
    return reason !== null && reason !== undefined && reason.length > 0 ? reason : '结束';
  }

  private scoreText(): string {
    const state = this.snapshot;
    if (state === null) {
      return '0 : 0';
    }
    const black = state.black_score ?? 0;
    const white = state.white_score ?? 0;
    if (this.game === 'memory' || this.game === 'linklink' || black > 0 || white > 0) {
      return `${black} : ${white}`;
    }
    return `${state.move_count ?? 0} 步`;
  }

  private sendMove(x: number, y: number): void {
    if (!this.canMove()) {
      return;
    }
    const payload: MovePayload = { x: x, y: y };
    if (this.socket !== null) {
      this.socket.sendFrame('MOVE', payload);
    }
  }

  private sendNewGame(): void {
    if (this.socket !== null) {
      this.socket.sendFrame('NEW_GAME', null);
    }
  }

  private async sendUndoRequest(): Promise<void> {
    if (this.socket !== null && this.phase() === 'playing') {
      const sent = await this.socket.sendFrame('UNDO_REQUEST', null);
      if (sent) {
        this.showBanner('已发送悔棋请求', 2000);
      } else {
        this.showBanner('连接已断开，悔棋请求未发送', 3000);
      }
    }
  }

  private sendSurrender(): void {
    if (this.phase() !== 'playing') {
      return;
    }
    confirmDialog('认输', '确定要认输吗？', () => {
      if (this.socket !== null) {
        this.socket.sendFrame('SURRENDER', null);
      }
    });
  }

  private async respondUndo(accept: boolean): Promise<void> {
    const payload: UndoRespondPayload = { accept: accept };
    if (this.socket === null) {
      return;
    }
    const sent = await this.socket.sendFrame('UNDO_RESPOND', payload);
    if (sent) {
      this.incomingUndo = false;
    } else {
      this.showBanner('连接已断开，回应未发送', 3000);
    }
  }

  private sendEmote(emote: string): void {
    const payload: EmotePayload = { emote: emote };
    if (this.socket !== null) {
      this.socket.sendFrame('EMOTE', payload);
    }
  }

  private handleBoardClick(x: number, y: number): void {
    const state = this.snapshot;
    if (state === null || !this.canMove()) {
      return;
    }
    const cols = this.cols();
    const rows = this.rows();
    const cells = state.cells ?? [];
    if (this.game === 'gomoku') {
      const pad = 20;
      const step = (BOARD_SIZE - pad * 2) / Math.max(1, cols - 1);
      const gx = Math.round((x - pad) / step);
      const gy = Math.round((y - pad) / step);
      if (gx < 0 || gy < 0 || gx >= cols || gy >= rows) {
        return;
      }
      const idx = gy * cols + gx;
      if (idx < cells.length && cells[idx] === 0) {
        this.sendMove(gx, gy);
      }
      return;
    }
    const cellW = BOARD_SIZE / cols;
    const cellH = BOARD_SIZE / rows;
    const cx = Math.floor(x / cellW);
    const cy = Math.floor(y / cellH);
    if (cx < 0 || cy < 0 || cx >= cols || cy >= rows) {
      return;
    }
    const idx = cy * cols + cx;
    if (this.game === 'tictactoe') {
      if (idx < cells.length && cells[idx] === 0) {
        this.sendMove(cx, cy);
      }
      return;
    }
    if (this.game === 'reversi') {
      const legal = state.legal_moves ?? [];
      if (legal.length > 0) {
        for (const move of legal) {
          if (move.length >= 2 && move[0] === cx && move[1] === cy) {
            this.sendMove(cx, cy);
            return;
          }
        }
      } else if (idx < cells.length && cells[idx] === 0) {
        this.sendMove(cx, cy);
      }
      return;
    }
    if (this.game === 'memory') {
      const states = state.states ?? [];
      if (idx < states.length && states[idx] !== 2) {
        this.sendMove(cx, cy);
      }
      return;
    }
    if (this.game === 'linklink') {
      if (idx < cells.length && cells[idx] > 0) {
        this.sendMove(cx, cy);
      }
    }
  }

  private drawBoard(): void {
    if (!this.canvasReady) {
      return;
    }
    const ctx = this.context;
    ctx.clearRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    const state = this.snapshot;
    if (state === null) {
      ctx.fillStyle = '#E6D9DE';
      ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
      return;
    }
    if (this.game === 'gomoku') {
      this.drawGomoku(ctx, state);
    } else if (this.game === 'tictactoe') {
      this.drawTicTacToe(ctx, state);
    } else if (this.game === 'reversi') {
      this.drawReversi(ctx, state);
    } else if (this.game === 'memory') {
      this.drawMemory(ctx, state);
    } else if (this.game === 'linklink') {
      this.drawLinkLink(ctx, state);
    }
  }

  private drawWinLine(ctx: CanvasRenderingContext2D, state: GameState, pad: number, step: number): void {
    const line = state.win_line;
    if (line === null || line === undefined || line.length < 2) {
      return;
    }
    const first = line[0];
    const last = line[line.length - 1];
    if (first.length < 2 || last.length < 2) {
      return;
    }
    ctx.strokeStyle = '#FF5C8A';
    ctx.lineWidth = 4;
    ctx.beginPath();
    ctx.moveTo(pad + first[0] * step, pad + first[1] * step);
    ctx.lineTo(pad + last[0] * step, pad + last[1] * step);
    ctx.stroke();
  }

  private drawGomoku(ctx: CanvasRenderingContext2D, state: GameState): void {
    const cols = this.cols();
    const rows = this.rows();
    const pad = 20;
    const step = (BOARD_SIZE - pad * 2) / Math.max(1, cols - 1);
    ctx.fillStyle = '#F2E0C7';
    ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    ctx.strokeStyle = '#8C6B4D';
    ctx.lineWidth = 1;
    for (let x = 0; x < cols; x++) {
      ctx.beginPath();
      ctx.moveTo(pad + x * step, pad);
      ctx.lineTo(pad + x * step, pad + (rows - 1) * step);
      ctx.stroke();
    }
    for (let y = 0; y < rows; y++) {
      ctx.beginPath();
      ctx.moveTo(pad, pad + y * step);
      ctx.lineTo(pad + (cols - 1) * step, pad + y * step);
      ctx.stroke();
    }
    if (cols === 15 && rows === 15) {
      const stars: number[][] = [[3, 3], [11, 3], [3, 11], [11, 11], [7, 7]];
      ctx.fillStyle = '#8C6B4D';
      for (const star of stars) {
        ctx.beginPath();
        ctx.arc(pad + star[0] * step, pad + star[1] * step, 3, 0, Math.PI * 2);
        ctx.fill();
      }
    }
    const cells = state.cells ?? [];
    const radius = step * 0.46;
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        const idx = y * cols + x;
        if (idx >= cells.length || cells[idx] === 0) {
          continue;
        }
        const cx = pad + x * step;
        const cy = pad + y * step;
        ctx.beginPath();
        ctx.arc(cx, cy, radius, 0, Math.PI * 2);
        ctx.fillStyle = cells[idx] === 1 ? '#1F2937' : '#FFFFFF';
        ctx.fill();
        ctx.strokeStyle = cells[idx] === 1 ? '#111827' : '#9CA3AF';
        ctx.lineWidth = 1;
        ctx.stroke();
      }
    }
    const last = state.last_move;
    if (last !== null && last !== undefined) {
      ctx.beginPath();
      ctx.arc(pad + last.x * step, pad + last.y * step, radius * 0.45, 0, Math.PI * 2);
      ctx.strokeStyle = '#FF5C8A';
      ctx.lineWidth = 2;
      ctx.stroke();
    }
    this.drawWinLine(ctx, state, pad, step);
  }

  private drawTicTacToe(ctx: CanvasRenderingContext2D, state: GameState): void {
    const cols = this.cols();
    const rows = this.rows();
    const cellW = BOARD_SIZE / cols;
    const cellH = BOARD_SIZE / rows;
    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    ctx.strokeStyle = '#D1C4CA';
    ctx.lineWidth = 2;
    for (let x = 0; x < cols; x++) {
      ctx.beginPath();
      ctx.moveTo(x * cellW + 4, 4);
      ctx.lineTo(x * cellW + 4, BOARD_SIZE - 4);
      ctx.stroke();
    }
    for (let y = 0; y < rows; y++) {
      ctx.beginPath();
      ctx.moveTo(4, y * cellH + 4);
      ctx.lineTo(BOARD_SIZE - 4, y * cellH + 4);
      ctx.stroke();
    }
    const cells = state.cells ?? [];
    ctx.font = 'bold 42px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        const idx = y * cols + x;
        if (idx >= cells.length || cells[idx] === 0) {
          continue;
        }
        ctx.fillStyle = cells[idx] === 1 ? '#FF5C8A' : '#9B87F5';
        ctx.fillText(cells[idx] === 1 ? '✕' : '◯', x * cellW + cellW / 2, y * cellH + cellH / 2);
      }
    }
    const line = state.win_line;
    if (line !== null && line !== undefined && line.length >= 2) {
      const first = line[0];
      const last = line[line.length - 1];
      ctx.strokeStyle = '#FF5C8A';
      ctx.lineWidth = 5;
      ctx.beginPath();
      ctx.moveTo(first[0] * cellW + cellW / 2, first[1] * cellH + cellH / 2);
      ctx.lineTo(last[0] * cellW + cellW / 2, last[1] * cellH + cellH / 2);
      ctx.stroke();
    }
  }

  private drawReversi(ctx: CanvasRenderingContext2D, state: GameState): void {
    const cols = this.cols();
    const rows = this.rows();
    const cellW = BOARD_SIZE / cols;
    const cellH = BOARD_SIZE / rows;
    ctx.fillStyle = '#2B734F';
    ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    ctx.strokeStyle = '#1F573B';
    ctx.lineWidth = 1;
    for (let x = 0; x <= cols; x++) {
      ctx.beginPath();
      ctx.moveTo(x * cellW, 0);
      ctx.lineTo(x * cellW, BOARD_SIZE);
      ctx.stroke();
    }
    for (let y = 0; y <= rows; y++) {
      ctx.beginPath();
      ctx.moveTo(0, y * cellH);
      ctx.lineTo(BOARD_SIZE, y * cellH);
      ctx.stroke();
    }
    const cells = state.cells ?? [];
    const radius = Math.min(cellW, cellH) * 0.36;
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        const idx = y * cols + x;
        if (idx >= cells.length || cells[idx] === 0) {
          continue;
        }
        const cx = x * cellW + cellW / 2;
        const cy = y * cellH + cellH / 2;
        ctx.beginPath();
        ctx.arc(cx, cy, radius, 0, Math.PI * 2);
        ctx.fillStyle = cells[idx] === 1 ? '#1F2937' : '#FFFFFF';
        ctx.fill();
        ctx.strokeStyle = cells[idx] === 1 ? '#111827' : '#9CA3AF';
        ctx.lineWidth = 1;
        ctx.stroke();
      }
    }
    if (this.canMove()) {
      const legal = state.legal_moves ?? [];
      ctx.fillStyle = '#D1FAE5';
      for (const move of legal) {
        if (move.length < 2) {
          continue;
        }
        ctx.beginPath();
        ctx.arc(move[0] * cellW + cellW / 2, move[1] * cellH + cellH / 2, Math.max(3, radius * 0.28), 0, Math.PI * 2);
        ctx.fill();
      }
    }
  }

  private drawMemory(ctx: CanvasRenderingContext2D, state: GameState): void {
    const cols = this.cols();
    const rows = this.rows();
    const cellW = BOARD_SIZE / cols;
    const cellH = BOARD_SIZE / rows;
    const tiles = state.tiles ?? [];
    const states = state.states ?? [];
    const icons = state.icons ?? [];
    ctx.fillStyle = '#FFF8FA';
    ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        const idx = y * cols + x;
        const cardState = idx < states.length ? states[idx] : 0;
        const left = x * cellW + 4;
        const top = y * cellH + 4;
        const width = cellW - 8;
        const height = cellH - 8;
        if (cardState === 0) {
          ctx.fillStyle = '#FF7FA0';
          ctx.fillRect(left, top, width, height);
          ctx.fillStyle = '#FFFFFF';
          ctx.font = '24px sans-serif';
          ctx.fillText('♥', left + width / 2, top + height / 2);
        } else {
          ctx.fillStyle = cardState === 2 ? '#EAE2E5' : '#FFFFFF';
          ctx.fillRect(left, top, width, height);
          ctx.strokeStyle = '#D1C4CA';
          ctx.lineWidth = 1;
          ctx.strokeRect(left, top, width, height);
          const tileValue = idx < tiles.length ? tiles[idx] : 1;
          const iconIndex = Math.max(0, Math.min(icons.length - 1, tileValue - 1));
          ctx.globalAlpha = cardState === 2 ? 0.45 : 1;
          ctx.font = '28px sans-serif';
          ctx.fillStyle = '#33262B';
          ctx.fillText(iconIndex >= 0 && iconIndex < icons.length ? icons[iconIndex] : '?', left + width / 2, top + height / 2);
          ctx.globalAlpha = 1;
        }
      }
    }
  }

  private drawLinkLink(ctx: CanvasRenderingContext2D, state: GameState): void {
    const cols = this.cols();
    const rows = this.rows();
    const cellW = BOARD_SIZE / cols;
    const cellH = BOARD_SIZE / rows;
    const cells = state.cells ?? [];
    const pending = state.pending ?? [];
    ctx.fillStyle = '#FFF8FA';
    ctx.fillRect(0, 0, BOARD_SIZE, BOARD_SIZE);
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    for (let y = 0; y < rows; y++) {
      for (let x = 0; x < cols; x++) {
        const idx = y * cols + x;
        const value = idx < cells.length ? cells[idx] : 0;
        if (value <= 0) {
          continue;
        }
        const left = x * cellW + 2;
        const top = y * cellH + 2;
        const width = cellW - 4;
        const height = cellH - 4;
        ctx.fillStyle = LINK_PALETTE[(value - 1) % LINK_PALETTE.length];
        ctx.fillRect(left, top, width, height);
        ctx.fillStyle = '#33262B';
        ctx.font = '13px sans-serif';
        ctx.fillText(`${value}`, left + width / 2, top + height / 2);
        if (pending.length >= 2 && pending[0] === x && pending[1] === y) {
          ctx.strokeStyle = '#FFFFFF';
          ctx.lineWidth = 3;
          ctx.strokeRect(left + 1, top + 1, width - 2, height - 2);
        }
      }
    }
  }

  @Builder
  private scoreboard() {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Column({ space: 4 }) {
            Row({ space: 4 }) {
              Column()
                .width(10)
                .height(10)
                .borderRadius(5)
                .backgroundColor(this.playerFor('black').online ? $r('app.color.love_mint') : $r('app.color.love_outline'))
              Text(this.playerFor('black').nickname)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            Text('黑方')
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column({ space: 3 }) {
            Text(this.scoreText())
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_primary'))
            LovePill({
              text: this.statusLine(),
              tone: this.canMove() ? 'mint' : 'secondary'
            })
          }
          .alignItems(HorizontalAlign.Center)

          Column({ space: 4 }) {
            Row({ space: 4 }) {
              Column()
                .width(10)
                .height(10)
                .borderRadius(5)
                .backgroundColor(this.playerFor('white').online ? $r('app.color.love_mint') : $r('app.color.love_outline'))
              Text(this.playerFor('white').nickname)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            Text('白方')
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.End)
          .layoutWeight(1)
        }
        .width('100%')

        if (this.myColor().length > 0) {
          Text(this.myColor() === 'black' ? '你执黑棋' : '你执白棋')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
        }
      }
      .width('100%')
    }
  }

  @Builder
  private phaseCard() {
    if (this.phase() === 'finished') {
      LoveSoftCard() {
        Column({ space: 8 }) {
          Text(this.resultText())
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
          Row({ space: 6 }) {
            LovePill({ text: this.endReasonLabel(), tone: 'peach' })
            LovePill({ text: this.scoreText(), tone: 'lavender' })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
    } else if (this.phase() === 'waiting') {
      LoveSoftCard() {
        Row({ space: 8 }) {
          Text('⏳')
            .fontSize(20)
          Text('等待对方加入对局…')
            .fontSize(14)
            .fontColor($r('app.color.love_secondary'))
            .layoutWeight(1)
        }
        .width('100%')
      }
    }
  }

  @Builder
  private emoteRow() {
    Column({ space: 6 }) {
      Text('发送表情')
        .fontSize(12)
        .fontColor($r('app.color.love_secondary'))
        .width('100%')
      Scroll() {
        Row({ space: 8 }) {
          ForEach(EMOTES, (emote: string) => {
            Text(emote)
              .fontSize(19)
              .width(38)
              .height(38)
              .textAlign(TextAlign.Center)
              .backgroundColor($r('app.color.love_surface'))
              .borderRadius(19)
              .border({ width: 1, color: $r('app.color.love_outline') })
              .onClick(() => {
                this.sendEmote(emote);
              })
          }, (emote: string) => emote)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  private undoSheet() {
    ModalSheet({
      title: '悔棋请求',
      sheetHeight: '38%',
      onClose: () => {
        this.respondUndo(false);
      }
    }) {
      Column({ space: 12 }) {
        Text('对方请求悔棋，是否同意？')
          .fontSize(15)
          .fontColor($r('app.color.love_text'))
          .width('100%')
        Row({ space: 10 }) {
          LoveSecondaryButton({
            title: '拒绝',
            onTap: () => {
              this.respondUndo(false);
            }
          })
            .layoutWeight(1)
          LovePrimaryButton({
            title: '同意',
            onTap: () => {
              this.respondUndo(true);
            }
          })
            .layoutWeight(1)
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  build() {
    Stack() {
      Column() {
        PageHeader({ title: `${this.gameEmoji()} ${this.gameTitle()}` })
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
              Text(this.emoteText)
                .fontSize(18)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(8)
            }
            if (this.loading) {
              LoveLoadingView()
            } else if (this.error.length > 0 && this.snapshot === null) {
              LoveErrorView({
                message: this.error,
                onRetry: () => {
                  this.loadState();
                }
              })
            } else {
              this.scoreboard()
              this.phaseCard()
              Column() {
                Canvas(this.context)
                  .width(BOARD_SIZE)
                  .height(BOARD_SIZE)
                  .borderRadius(16)
                  .clip(true)
                  .onReady(() => {
                    this.canvasReady = true;
                    this.drawBoard();
                  })
                  .onClick((event: ClickEvent) => {
                    this.handleBoardClick(event.x, event.y);
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)

              Text(this.canMove() ? '点击棋盘落子' : (this.phase() === 'playing' ? '等待对方落子' : ''))
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))

              if (this.phase() !== 'finished') {
                Row({ space: 10 }) {
                  LoveSecondaryButton({
                    title: '悔棋',
                    usable: this.phase() === 'playing',
                    onTap: () => {
                      this.sendUndoRequest();
                    }
                  })
                    .layoutWeight(1)
                  LoveSecondaryButton({
                    title: '认输',
                    usable: this.phase() === 'playing',
                    onTap: () => {
                      this.sendSurrender();
                    }
                  })
                    .layoutWeight(1)
                }
                .width('100%')
              }
              LovePrimaryButton({
                title: this.phase() === 'finished' ? '再来一局' : (this.phase() === 'waiting' ? '开始新对局' : '新开一局'),
                onTap: () => {
                  this.sendNewGame();
                }
              })
              this.emoteRow()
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

      if (this.incomingUndo) {
        this.undoSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
