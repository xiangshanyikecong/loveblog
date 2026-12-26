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
import { ApiError } from '../net/ApiError';
import { QueryParam } from '../net/ApiClient';
import { CottageSocket, SocketFrame } from '../net/CottageSocket';
import { AvPlayerEngine } from '../net/AvPlayerEngine';
import { Format } from '../core/Format';
import {
  CookieImport,
  ListenCurrent,
  ListenHistoryList,
  ListenHistoryRow,
  ListenPartner,
  ListenState,
  SongLyric,
  SongLyricLine,
  SongMeta,
  SongMetaList,
  SongSearch,
  SongUrl,
  ToplistItem,
  ToplistList
} from '../core/MediaModels';
import {
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  LoveTextField,
  PageHeader
} from '../design/Components';

interface PlayPayload {
  song_id: string;
  position_ms: number;
  song_meta?: SongMeta;
}

interface PositionPayload {
  position_ms: number;
}

interface NextPayload {
  expected_song_id: string;
}

interface QueueAppendPayload {
  song_id: string;
  song_meta: SongMeta;
}

interface QueueRemovePayload {
  index: number;
  song_id: string;
}

interface CookieExpiredPayload {
  user_uid?: string;
}

interface ErrorPayload {
  message?: string;
}

class SongUrlCacheEntry {
  url: string = '';
  expiresAtMs: number = 0;
  failedAtMs: number = 0;
}

class LyricLineView {
  key: string = '';
  text: string = '';
  translation: string = '';
  active: boolean = false;
}

interface SongLyricView {
  timeMs: number;
  text: string;
  translation: string;
}

const LYRIC_KIND_NONE = 'none';

@Entry
@Component
struct ListenPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State connected: boolean = false;
  @State currentSongId: string = '';
  @State currentTitle: string = '';
  @State currentArtist: string = '';
  @State currentAlbum: string = '';
  @State currentCover: string = '';
  @State queue: SongMeta[] = [];
  @State partners: ListenPartner[] = [];
  @State roomPaused: boolean = true;
  @State playing: boolean = false;
  @State resolving: boolean = false;
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State sliderValue: number = 0;
  @State lyricLoading: boolean = false;
  @State lyricKind: string = LYRIC_KIND_NONE;
  @State lyricLines: SongLyricView[] = [];
  @State currentLyricIndex: number = 0;
  @State loginPanelForced: boolean = false;
  @State cookieDraft: string = '';
  @State importingCookie: boolean = false;

  @State activeTab: number = 0;
  @State searchKeyword: string = '';
  @State searchResults: SongMeta[] = [];
  @State searchLoading: boolean = false;
  @State topLists: ToplistItem[] = [];
  @State selectedToplistId: string = '';
  @State selectedToplistName: string = '';
  @State toplistTracks: SongMeta[] = [];
  @State toplistLoading: boolean = false;
  @State historyRows: ListenHistoryRow[] = [];
  @State historyLoading: boolean = false;
  @State localTracks: SongMeta[] = [];
  @State localLoading: boolean = false;

  private selfUid: string = '';
  private socket: CottageSocket | null = null;
  private engine: AvPlayerEngine = new AvPlayerEngine();
  private heartbeatTimer: number = -1;
  private tickTimer: number = -1;
  private retryTimer: number = -1;
  private stateGeneration: number = 0;
  private loadGeneration: number = 0;
  private lastAppliedSeq: number = -1;
  private lastCurrent: ListenCurrent | null = null;
  private loadedSongId: string = '';
  private loadingSongId: string = '';
  private pendingInitialSeek: number = -1;
  private pendingPlayWhenReady: boolean = false;
  private sliderDragging: boolean = false;
  private stalledTicks: number = 0;
  private lastEnginePosition: number = -1;
  private urlCache: Map<string, SongUrlCacheEntry> = new Map<string, SongUrlCacheEntry>();

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.setupEngine();
    this.connectSocket();
    this.heartbeatTimer = setInterval(() => {
      if (this.socket !== null) {
        this.socket.sendFrame('HEARTBEAT', null);
      }
    }, 20000);
    this.tickTimer = setInterval(() => {
      this.onTick();
    }, 500);
    this.start();
  }

  aboutToDisappear(): void {
    if (this.heartbeatTimer !== -1) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = -1;
    }
    if (this.tickTimer !== -1) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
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
  }

  private setupEngine(): void {
    this.engine.onPrepared = (preparedDuration: number) => {
      this.resolving = false;
      if (preparedDuration > 0) {
        this.durationMs = preparedDuration;
      }
      let target = this.pendingInitialSeek;
      this.pendingInitialSeek = -1;
      if (target >= 0) {
        if (this.durationMs > 0 && target > this.durationMs) {
          target = this.durationMs;
        }
        this.positionMs = target;
        if (!this.sliderDragging) {
          this.sliderValue = target;
        }
        this.engine.seek(target);
      }
      if (this.pendingPlayWhenReady) {
        this.pendingPlayWhenReady = false;
        this.engine.play();
        this.playing = true;
      } else {
        this.engine.pause();
        this.playing = false;
      }
      this.stalledTicks = 0;
      this.lastEnginePosition = -1;
    };
    this.engine.onTime = (ms: number) => {
      this.positionMs = ms;
      if (!this.sliderDragging) {
        this.sliderValue = ms;
      }
      this.stalledTicks = 0;
      this.updateLyricIndex(ms);
    };
    this.engine.onCompleted = () => {
      this.playing = false;
      const payload: NextPayload = { expected_song_id: this.currentSongId };
      if (this.socket !== null) {
        this.socket.sendFrame('NEXT', payload);
      }
      setTimeout(() => {
        this.loadState(false);
      }, 250);
    };
    this.engine.onError = () => {
      this.playing = false;
      this.resolving = false;
      this.loadedSongId = '';
      this.stalledTicks = 0;
      this.message = '播放失败，正在重新同步…';
      if (this.retryTimer !== -1) {
        clearTimeout(this.retryTimer);
      }
      this.retryTimer = setTimeout(() => {
        this.retryTimer = -1;
        this.loadState(true);
      }, 3000);
    };
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/listen/ws'));
    socket.onOpen = () => {
      this.connected = true;
      this.loadState(true);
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

  private async start(): Promise<void> {
    await this.loadState(true);
    this.loading = false;
  }

  private applyPartners(partners: ListenPartner[]): void {
    this.partners = partners;
  }

  private async loadState(force: boolean): Promise<void> {
    const generation = this.stateGeneration + 1;
    this.stateGeneration = generation;
    try {
      const state = await AppEnv.getInstance().api.get<ListenState>('/cottage/listen/state');
      const receivedAt = Date.now();
      if (generation !== this.stateGeneration) {
        return;
      }
      if (!force && state.event_seq < this.lastAppliedSeq) {
        return;
      }
      this.lastAppliedSeq = state.event_seq;
      this.queue = state.queue;
      this.applyPartners(state.partners);
      this.error = '';
      if (state.current === null || state.current === undefined || state.current.song_id === null ||
        state.current.song_id === undefined || state.current.song_id.length === 0) {
        this.lastCurrent = null;
        this.currentSongId = '';
        this.currentTitle = '';
        this.currentArtist = '';
        this.currentAlbum = '';
        this.currentCover = '';
        this.roomPaused = true;
        this.playing = false;
        this.positionMs = 0;
        this.sliderValue = 0;
        this.engine.pause();
        return;
      }
      this.applyCurrent(state.current, false, receivedAt);
    } catch (loadError) {
      if (generation === this.stateGeneration) {
        this.error = ApiError.describe(loadError as Object);
      }
    }
  }

  private updateSongMeta(meta: SongMeta | null | undefined): void {
    if (meta === null || meta === undefined) {
      return;
    }
    this.currentTitle = meta.name;
    this.currentArtist = meta.artists !== null && meta.artists !== undefined ? meta.artists.join(' / ') : '';
    this.currentAlbum = meta.album ?? '';
    this.currentCover = meta.cover_url ?? '';
    if (meta.duration_ms !== null && meta.duration_ms !== undefined && meta.duration_ms > 0) {
      this.durationMs = meta.duration_ms;
    }
  }

  private applyCurrent(current: ListenCurrent, forceReload: boolean, serverReceivedAt: number = Date.now()): void {
    this.lastCurrent = current;
    const songId = current.song_id ?? '';
    if (songId.length === 0) {
      return;
    }
    this.updateSongMeta(current.song_meta);
    const elapsed = current.paused ? 0 : Math.max(0, Date.now() - serverReceivedAt);
    let target = current.position_ms + elapsed;
    if (this.durationMs > 0 && target > this.durationMs) {
      target = this.durationMs;
    }
    this.roomPaused = current.paused;
    this.positionMs = target;
    this.updateLyricIndex(target);
    if (!this.sliderDragging) {
      this.sliderValue = target;
    }
    if (this.currentSongId !== songId) {
      this.currentSongId = songId;
      this.loadLyric(songId);
    }
    if (this.resolving && this.loadingSongId === songId) {
      this.pendingInitialSeek = target;
      this.pendingPlayWhenReady = !current.paused;
      if (current.paused) {
        this.engine.pause();
      }
      return;
    }
    if (this.loadedSongId === songId && !forceReload && !this.resolving) {
      this.pendingInitialSeek = target;
      this.pendingPlayWhenReady = !current.paused;
      if (current.paused) {
        this.engine.pause();
        this.playing = false;
        if (Math.abs(this.engine.currentPositionMs() - target) > 800) {
          this.engine.seek(target);
        }
      } else {
        const drift = Math.abs(this.engine.currentPositionMs() - target);
        if (drift > 1500 || !this.engine.isPlaying()) {
          this.engine.seek(target);
        }
        this.engine.play();
        this.playing = true;
      }
      return;
    }
    this.loadAndPlay(songId, current.song_meta, target, !current.paused);
  }

  private async loadAndPlay(songId: string, meta: SongMeta | null | undefined, targetPos: number, shouldPlay: boolean): Promise<void> {
    if (this.resolving && this.loadingSongId === songId) {
      return;
    }
    this.loadGeneration += 1;
    const generation = this.loadGeneration;
    this.loadingSongId = songId;
    this.resolving = true;
    this.pendingInitialSeek = targetPos;
    this.pendingPlayWhenReady = shouldPlay;
    this.playing = false;
    if (meta !== null && meta !== undefined) {
      this.updateSongMeta(meta);
    }
    const url = await this.resolveSongUrl(songId);
    if (generation !== this.loadGeneration) {
      return;
    }
    if (url.length === 0) {
      this.resolving = false;
      this.loadingSongId = '';
      this.loadedSongId = '';
      this.message = '该歌曲暂无可用音源，或需要登录网易云';
      return;
    }
    this.loadedSongId = songId;
    this.loadingSongId = '';
    await this.engine.loadUrl(url);
  }

  private async resolveSongUrl(songId: string): Promise<string> {
    const now = Date.now();
    const cached = this.urlCache.get(songId);
    if (cached !== undefined) {
      if (cached.url.length > 0 && cached.expiresAtMs > now + 5000) {
        return cached.url;
      }
      if (cached.url.length === 0 && cached.failedAtMs > 0 && now - cached.failedAtMs < 3000) {
        return '';
      }
    }
    try {
      const response = await AppEnv.getInstance().api.get<SongUrl>(`/cottage/listen/songs/${songId}/url`);
      const entry = new SongUrlCacheEntry();
      if (response.url === null || response.url === undefined || response.url.length === 0) {
        entry.url = '';
        entry.failedAtMs = Date.now();
        this.urlCache.set(songId, entry);
        return '';
      }
      entry.url = response.url;
      const maxTtl = Date.now() + 600000;
      const expires = response.expires_at_ms !== null && response.expires_at_ms !== undefined
        ? response.expires_at_ms - 60000 : maxTtl;
      entry.expiresAtMs = Math.min(maxTtl, expires);
      this.urlCache.set(songId, entry);
      return entry.url;
    } catch (error) {
      const entry = new SongUrlCacheEntry();
      entry.url = '';
      entry.failedAtMs = Date.now();
      this.urlCache.set(songId, entry);
      return '';
    }
  }

  private async loadLyric(songId: string): Promise<void> {
    this.lyricLoading = true;
    this.lyricKind = LYRIC_KIND_NONE;
    this.lyricLines = [];
    this.currentLyricIndex = 0;
    try {
      const lyric = await AppEnv.getInstance().api.get<SongLyric>(`/cottage/listen/songs/${songId}/lyric`);
      if (this.currentSongId !== songId) {
        return;
      }
      this.lyricKind = lyric.kind;
      const view: SongLyricView[] = [];
      const sorted = lyric.lines.slice();
      sorted.sort((a: SongLyricLine, b: SongLyricLine): number => a.time_ms - b.time_ms);
      let index = 0;
      for (const line of sorted) {
        view.push({
          timeMs: line.time_ms,
          text: line.text,
          translation: line.trans ?? ''
        });
        index += 1;
      }
      this.lyricLines = view;
    } catch (error) {
      if (this.currentSongId === songId) {
        this.lyricKind = LYRIC_KIND_NONE;
        this.lyricLines = [];
      }
    } finally {
      if (this.currentSongId === songId) {
        this.lyricLoading = false;
      }
    }
  }

  private updateLyricIndex(positionMs: number): void {
    if (this.lyricLines.length === 0) {
      return;
    }
    let index = 0;
    for (let i = 0; i < this.lyricLines.length; i++) {
      if (this.lyricLines[i].timeMs <= positionMs) {
        index = i;
      } else {
        break;
      }
    }
    if (index !== this.currentLyricIndex) {
      this.currentLyricIndex = index;
    }
  }

  private visibleLyrics(): LyricLineView[] {
    const out: LyricLineView[] = [];
    if (this.lyricLines.length === 0) {
      return out;
    }
    const start = Math.max(0, this.currentLyricIndex - 1);
    const end = Math.min(this.lyricLines.length, this.currentLyricIndex + 4);
    for (let i = start; i < end; i++) {
      const line = this.lyricLines[i];
      const view = new LyricLineView();
      view.key = `${i}-${line.timeMs}`;
      view.text = line.text;
      view.translation = line.translation;
      view.active = i === this.currentLyricIndex;
      out.push(view);
    }
    return out;
  }

  private onTick(): void {
    const duration = this.engine.currentDurationMs();
    if (duration > 0) {
      this.durationMs = duration;
    }
    if (this.engine.isPlaying()) {
      this.playing = true;
      this.stalledTicks = 0;
      const pos = this.engine.currentPositionMs();
      this.lastEnginePosition = pos;
      this.positionMs = pos;
      if (!this.sliderDragging) {
        this.sliderValue = pos;
      }
      this.updateLyricIndex(pos);
      return;
    }
    this.playing = false;
    if (this.roomPaused || this.currentSongId.length === 0 || this.loadedSongId !== this.currentSongId ||
      this.resolving) {
      this.stalledTicks = 0;
      return;
    }
    const pos = this.engine.currentPositionMs();
    if (pos !== this.lastEnginePosition) {
      this.lastEnginePosition = pos;
      this.stalledTicks = 0;
      return;
    }
    this.stalledTicks += 1;
    if (this.stalledTicks >= 6) {
      this.stalledTicks = 0;
      this.message = '检测到播放停滞，正在重新同步…';
      this.loadState(true);
    }
  }

  private handleFrame(frame: SocketFrame): void {
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'COOKIE_EXPIRED') {
      const payload = frame.payload as CookieExpiredPayload | null;
      if (payload !== null && payload.user_uid !== undefined && payload.user_uid === this.selfUid) {
        this.loginPanelForced = true;
      }
      this.loadState(true);
      return;
    }
    if (type === 'LOGIN_OK') {
      this.loginPanelForced = false;
      this.loadState(true);
      return;
    }
    if (type === 'LOGOUT') {
      this.loadState(true);
      return;
    }
    if (type === 'ERROR') {
      const payload = frame.payload as ErrorPayload | null;
      if (payload !== null && payload.message !== undefined) {
        this.message = payload.message;
      }
      return;
    }
    if (type === 'AUTO_PAUSED') {
      this.message = '歌曲播放结束，已自动暂停';
      this.loadState(true);
      return;
    }
    if (type === 'PLAY' || type === 'PAUSE' || type === 'SEEK' || type === 'NEXT' || type === 'PREV' ||
      type === 'QUEUE_APPEND' || type === 'QUEUE_REMOVE' || type === 'QUEUE_CLEAR') {
      this.loadState(false);
      if (type === 'PLAY' || type === 'NEXT') {
        this.loadHistoryFeed();
      }
    }
  }

  private afterActionSync(): void {
    setTimeout(() => {
      this.loadState(true);
    }, 250);
  }

  private togglePlayPause(): void {
    if (this.currentSongId.length === 0) {
      return;
    }
    if (this.roomPaused) {
      const position = this.positionMs > 0 ? this.positionMs : this.sliderValue;
      const payload: PlayPayload = {
        song_id: this.currentSongId,
        position_ms: Math.round(position),
        song_meta: this.currentMeta()
      };
      if (this.socket !== null) {
        this.socket.sendFrame('PLAY', payload);
      }
      if (this.loadedSongId !== this.currentSongId) {
        this.pendingPlayWhenReady = true;
        this.engine.play();
        this.playing = true;
        this.afterActionSync();
        return;
      }
      this.engine.seek(position);
      this.engine.play();
      this.playing = true;
      this.afterActionSync();
    } else {
      const position = this.engine.isPlaying() ? this.engine.currentPositionMs() : this.positionMs;
      const payload: PositionPayload = { position_ms: Math.round(position) };
      if (this.socket !== null) {
        this.socket.sendFrame('PAUSE', payload);
      }
      this.engine.pause();
      this.playing = false;
      this.afterActionSync();
    }
  }

  private currentMeta(): SongMeta {
    const meta: SongMeta = {
      song_id: this.currentSongId,
      name: this.currentTitle.length > 0 ? this.currentTitle : '未知歌曲',
      artists: this.currentArtist.length > 0 ? this.currentArtist.split(' / ') : []
    };
    if (this.currentAlbum.length > 0) {
      meta.album = this.currentAlbum;
    }
    if (this.durationMs > 0) {
      meta.duration_ms = this.durationMs;
    }
    if (this.currentCover.length > 0) {
      meta.cover_url = this.currentCover;
    }
    return meta;
  }

  private seekTo(positionMs: number): void {
    if (this.currentSongId.length === 0) {
      return;
    }
    const clamped = Math.max(0, Math.min(positionMs, this.durationMs > 0 ? this.durationMs : positionMs));
    this.positionMs = clamped;
    this.sliderValue = clamped;
    this.engine.seek(clamped);
    const payload: PositionPayload = { position_ms: Math.round(clamped) };
    if (this.socket !== null) {
      this.socket.sendFrame('SEEK', payload);
    }
    this.afterActionSync();
  }

  private sendPrev(): void {
    if (this.socket !== null) {
      this.socket.sendFrame('PREV', null);
    }
    this.afterActionSync();
  }

  private sendNext(): void {
    const payload: NextPayload = { expected_song_id: this.currentSongId };
    if (this.socket !== null) {
      this.socket.sendFrame('NEXT', payload);
    }
    this.afterActionSync();
  }

  private playSong(song: SongMeta): void {
    const payload: PlayPayload = {
      song_id: song.song_id,
      position_ms: 0,
      song_meta: song
    };
    if (this.socket !== null) {
      this.socket.sendFrame('PLAY', payload);
    }
    this.afterActionSync();
  }

  private queueSong(song: SongMeta): void {
    const payload: QueueAppendPayload = { song_id: song.song_id, song_meta: song };
    if (this.socket !== null) {
      this.socket.sendFrame('QUEUE_APPEND', payload);
    }
    this.afterActionSync();
  }

  private removeQueue(index: number): void {
    if (index < 0 || index >= this.queue.length) {
      return;
    }
    const payload: QueueRemovePayload = { index: index, song_id: this.queue[index].song_id };
    if (this.socket !== null) {
      this.socket.sendFrame('QUEUE_REMOVE', payload);
    }
    this.afterActionSync();
  }

  private clearQueue(): void {
    if (this.socket !== null) {
      this.socket.sendFrame('QUEUE_CLEAR', null);
    }
    this.afterActionSync();
  }

  private async importCookie(): Promise<void> {
    const value = this.cookieDraft.trim();
    if (!value.includes('MUSIC_U=')) {
      this.message = 'Cookie 需包含 MUSIC_U';
      return;
    }
    this.importingCookie = true;
    try {
      const body: CookieImport = { cookie: value };
      await AppEnv.getInstance().api.postVoid('/cottage/listen/auth/import-cookie', body);
      this.cookieDraft = '';
      this.loginPanelForced = false;
      this.message = '网易云音乐已登录';
      await this.loadState(true);
    } catch (importError) {
      if (importError instanceof ApiError && importError.kind === 'http' && importError.status === 409) {
        this.loginPanelForced = true;
        this.message = 'Cookie 已失效，请重新导入';
      } else {
        this.message = ApiError.describe(importError as Object);
      }
    } finally {
      this.importingCookie = false;
    }
  }

  private selectTab(index: number): void {
    this.activeTab = index;
    if (index === 1 && this.topLists.length === 0 && !this.toplistLoading) {
      this.loadToplists();
    } else if (index === 2 && this.historyRows.length === 0 && !this.historyLoading) {
      this.loadHistoryFeed();
    } else if (index === 3 && this.localTracks.length === 0 && !this.localLoading) {
      this.loadLocalTracks();
    }
  }

  private async loadToplists(): Promise<void> {
    this.toplistLoading = true;
    try {
      const list = await AppEnv.getInstance().api.get<ToplistList>('/cottage/listen/discover/toplist');
      this.topLists = list.items;
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.toplistLoading = false;
    }
  }

  private async loadToplistTracks(item: ToplistItem): Promise<void> {
    this.selectedToplistId = item.toplist_id;
    this.selectedToplistName = item.name;
    this.toplistTracks = [];
    this.toplistLoading = true;
    try {
      const list = await AppEnv.getInstance().api.get<SongMetaList>(
        `/cottage/listen/discover/toplist/${item.toplist_id}/tracks`
      );
      if (this.selectedToplistId === item.toplist_id) {
        this.toplistTracks = list.items;
      }
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.toplistLoading = false;
    }
  }

  private async loadHistoryFeed(): Promise<void> {
    this.historyLoading = true;
    try {
      const list = await AppEnv.getInstance().api.get<ListenHistoryList>(
        '/cottage/listen/history', [new QueryParam('limit', '50')]
      );
      this.historyRows = list.items;
    } catch (error) {
      // History is secondary; keep quiet on failure.
    } finally {
      this.historyLoading = false;
    }
  }

  private async loadLocalTracks(): Promise<void> {
    this.localLoading = true;
    try {
      const list = await AppEnv.getInstance().api.get<SongMetaList>('/cottage/listen/local-tracks');
      this.localTracks = list.items;
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.localLoading = false;
    }
  }

  private async deleteLocalTrack(song: SongMeta): Promise<void> {
    try {
      await AppEnv.getInstance().api.delVoid(`/cottage/listen/local-tracks/${song.song_id}`);
      this.localTracks = this.localTracks.filter((item: SongMeta): boolean => item.song_id !== song.song_id);
      this.message = '已删除本地曲目';
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    }
  }

  private async doSearch(): Promise<void> {
    const keyword = this.searchKeyword.trim();
    if (keyword.length === 0) {
      return;
    }
    this.searchLoading = true;
    try {
      const result = await AppEnv.getInstance().api.get<SongSearch>(
        '/cottage/listen/search', [new QueryParam('keyword', keyword)]
      );
      this.searchResults = result.items;
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.searchLoading = false;
    }
  }

  private historyToSong(row: ListenHistoryRow): SongMeta {
    return {
      song_id: row.song_id,
      name: row.name,
      artists: row.artists,
      album: row.album,
      duration_ms: row.duration_ms,
      cover_url: row.cover_url
    };
  }

  private timeLabel(ms: number): string {
    return Format.formatHMS(ms);
  }

  private partnerSummary(): string {
    if (this.partners.length === 0) {
      return '同步中';
    }
    return `同步 ${this.partners.length} 人`;
  }

  private coverPlaceholder(): string {
    return '🎵';
  }

  @Builder
  private nowPlayingCard() {
    LoveSoftCard() {
      Column({ space: 10 }) {
        Row({ space: 6 }) {
          Column()
            .width(8)
            .height(8)
            .borderRadius(4)
            .backgroundColor(this.connected ? $r('app.color.love_mint') : $r('app.color.love_outline'))
          Text(this.partnerSummary())
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
          if (this.resolving) {
            Text('解析音源中…')
              .fontSize(12)
              .fontColor($r('app.color.love_primary'))
          }
          Blank()
          if (this.currentSongId.length > 0) {
            LovePill({ text: this.roomPaused ? '已暂停' : '播放中', tone: this.roomPaused ? 'secondary' : 'mint' })
          }
        }
        .width('100%')

        Row({ space: 12 }) {
          if (this.currentCover.length > 0) {
            LoveImage({ path: this.currentCover, imageRadius: 12 })
              .width(72)
              .height(72)
          } else {
            Column() {
              Text(this.coverPlaceholder())
                .fontSize(30)
            }
            .width(72)
            .height(72)
            .justifyContent(FlexAlign.Center)
            .backgroundColor($r('app.color.love_background'))
            .borderRadius(12)
          }
          Column({ space: 4 }) {
            Text(this.currentTitle.length > 0 ? this.currentTitle : '还没有正在播放的歌曲')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.currentArtist.length > 0 ? this.currentArtist : '在下方搜索歌曲，邀请 Ta 一起听')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.currentAlbum.length > 0) {
              Text(this.currentAlbum)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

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
          .enabled(this.currentSongId.length > 0)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.sliderValue = value;
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.sliderDragging = true;
            } else {
              this.sliderDragging = false;
              this.seekTo(value);
            }
          })
        Row() {
          Text(this.timeLabel(this.positionMs))
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
          Blank()
          Text(this.timeLabel(this.durationMs))
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')

        Row({ space: 24 }) {
          Text('⏮')
            .fontSize(24)
            .fontColor($r('app.color.love_text'))
            .width(44)
            .height(44)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.sendPrev();
            })
          Column() {
            Text(this.playing ? '⏸' : '▶')
              .fontSize(26)
              .fontColor(Color.White)
          }
          .width(56)
          .height(56)
          .justifyContent(FlexAlign.Center)
          .borderRadius(28)
          .linearGradient({
            angle: 135,
            colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
          })
          .onClick(() => {
            this.togglePlayPause();
          })
          Text('⏭')
            .fontSize(24)
            .fontColor($r('app.color.love_text'))
            .width(44)
            .height(44)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.sendNext();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
    }
  }

  @Builder
  private lyricPanel() {
    Column({ space: 6 }) {
      if (this.lyricLoading) {
        LoveLoadingView({ text: '加载歌词…' })
      } else if (this.lyricKind === 'instrumental') {
        Text('纯音乐，请欣赏')
          .fontSize(14)
          .fontColor($r('app.color.love_secondary'))
      } else if (this.lyricLines.length === 0) {
        Text('暂无歌词')
          .fontSize(14)
          .fontColor($r('app.color.love_secondary'))
      } else {
        ForEach(this.visibleLyrics(), (line: LyricLineView) => {
          Column({ space: 2 }) {
            Text(line.text)
              .fontSize(line.active ? 16 : 13)
              .fontWeight(line.active ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(line.active ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
              .textAlign(TextAlign.Center)
              .width('100%')
            if (line.translation.length > 0) {
              Text(line.translation)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
                .textAlign(TextAlign.Center)
                .width('100%')
            }
          }
          .width('100%')
          .padding({ top: 2, bottom: 2 })
        }, (line: LyricLineView) => line.key)
      }
    }
    .width('100%')
    .height(170)
    .justifyContent(FlexAlign.Center)
    .padding(12)
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(16)
  }

  @Builder
  private neteaseLoginCard() {
    LoveSoftCard() {
      Column({ space: 10 }) {
        LoveSectionTitle({ text: '网易云登录' })
        Row({ space: 6 }) {
          ForEach(this.partners, (partner: ListenPartner) => {
            LovePill({
              text: partner.nickname,
              tone: partner.netease_logged_in ? 'mint' : 'secondary'
            })
          }, (partner: ListenPartner) => partner.user_uid)
        }
        .width('100%')
        LoveTextField({
          label: '导入网易云 Cookie',
          value: this.cookieDraft,
          placeholder: '粘贴包含 MUSIC_U= 的 Cookie',
          multiline: true,
          minHeight: 72,
          onChange: (value: string) => {
            this.cookieDraft = value;
          }
        })
        Button(this.importingCookie ? '导入中…' : '导入 Cookie', { type: ButtonType.Capsule })
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.love_primary'))
          .height(40)
          .width('100%')
          .enabled(!this.importingCookie && this.cookieDraft.includes('MUSIC_U='))
          .onClick(() => {
            this.importCookie();
          })
      }
      .width('100%')
    }
  }

  @Builder
  private libraryTabs() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(['搜索', '榜单', '历史', '本地', '队列'], (label: string, index: number) => {
          Text(label)
            .fontSize(13)
            .fontWeight(this.activeTab === index ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(this.activeTab === index ? Color.White : $r('app.color.love_secondary'))
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .backgroundColor(this.activeTab === index ? $r('app.color.love_primary') : $r('app.color.love_surface'))
            .borderRadius(16)
            .onClick(() => {
              this.selectTab(index);
            })
        }, (label: string, index: number) => label)
      }
      .padding({ top: 2, bottom: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  private songRow(song: SongMeta, queueable: boolean) {
    Row({ space: 10 }) {
      if (song.cover_url !== null && song.cover_url !== undefined && song.cover_url.length > 0) {
        LoveImage({ path: song.cover_url, imageRadius: 8 })
          .width(46)
          .height(46)
      } else {
        Column() {
          Text('🎵')
            .fontSize(20)
        }
        .width(46)
        .height(46)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.love_background'))
        .borderRadius(8)
      }
      Column({ space: 2 }) {
        Text(song.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(song.artists !== null && song.artists !== undefined && song.artists.length > 0
          ? song.artists.join(' / ') : '未知歌手')
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        this.playSong(song);
      })
      Text('▶')
        .fontSize(16)
        .fontColor($r('app.color.love_primary'))
        .width(32)
        .height(32)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.playSong(song);
        })
      if (queueable) {
        Text('＋')
          .fontSize(20)
          .fontColor($r('app.color.love_primary'))
          .width(32)
          .height(32)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.queueSong(song);
          })
      }
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  @Builder
  private searchTab() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.searchKeyword, placeholder: '搜索歌曲、歌手' })
          .fontSize(14)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_surface'))
          .borderRadius(12)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .height(42)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.searchKeyword = value;
          })
        Button(this.searchLoading ? '…' : '搜索', { type: ButtonType.Capsule })
          .fontSize(13)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.love_primary'))
          .height(40)
          .padding({ left: 14, right: 14 })
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      if (this.searchLoading) {
        LoveLoadingView()
      } else if (this.searchResults.length === 0) {
        Text('输入关键词搜索网易云歌曲')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .padding(16)
      } else {
        ForEach(this.searchResults, (song: SongMeta) => {
          this.songRow(song, true)
        }, (song: SongMeta) => song.song_id)
      }
    }
    .width('100%')
  }

  @Builder
  private toplistTab() {
    Column({ space: 8 }) {
      if (this.selectedToplistId.length > 0) {
        Row({ space: 8 }) {
          Text('‹ 返回榜单')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_primary'))
            .onClick(() => {
              this.selectedToplistId = '';
              this.selectedToplistName = '';
              this.toplistTracks = [];
            })
          Text(this.selectedToplistName)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        if (this.toplistLoading) {
          LoveLoadingView()
        } else if (this.toplistTracks.length === 0) {
          Text('该榜单暂无曲目')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        } else {
          ForEach(this.toplistTracks, (song: SongMeta) => {
            this.songRow(song, true)
          }, (song: SongMeta) => song.song_id)
        }
      } else if (this.toplistLoading) {
        LoveLoadingView()
      } else if (this.topLists.length === 0) {
        Text('暂无可用榜单')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
      } else {
        ForEach(this.topLists, (item: ToplistItem) => {
          Row({ space: 10 }) {
            if (item.cover_url !== null && item.cover_url !== undefined && item.cover_url.length > 0) {
              LoveImage({ path: item.cover_url, imageRadius: 8 })
                .width(48)
                .height(48)
            } else {
              Column() {
                Text('🎼')
                  .fontSize(20)
              }
              .width(48)
              .height(48)
              .justifyContent(FlexAlign.Center)
              .backgroundColor($r('app.color.love_background'))
              .borderRadius(8)
            }
            Column({ space: 2 }) {
              Text(item.name)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
              Text(`${item.track_count} 首${item.update_frequency !== null && item.update_frequency !== undefined ? ' · ' + item.update_frequency : ''}`)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding({ top: 6, bottom: 6 })
          .onClick(() => {
            this.loadToplistTracks(item);
          })
        }, (item: ToplistItem) => item.toplist_id)
      }
    }
    .width('100%')
  }

  @Builder
  private historyTab() {
    Column({ space: 6 }) {
      if (this.historyLoading) {
        LoveLoadingView()
      } else if (this.historyRows.length === 0) {
        Text('还没有一起听歌的历史记录')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .padding(12)
      } else {
        ForEach(this.historyRows, (row: ListenHistoryRow) => {
          this.songRow(this.historyToSong(row), true)
        }, (row: ListenHistoryRow) => `${row.song_id}-${row.played_at_ms}`)
      }
    }
    .width('100%')
  }

  @Builder
  private localTab() {
    Column({ space: 6 }) {
      if (this.localLoading) {
        LoveLoadingView()
      } else if (this.localTracks.length === 0) {
        Text('暂无本地曲目')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .padding(12)
      } else {
        ForEach(this.localTracks, (song: SongMeta) => {
          Row({ space: 6 }) {
            Column() {
              this.songRow(song, true)
            }
            .layoutWeight(1)
            Text('删除')
              .fontSize(12)
              .fontColor($r('app.color.love_rose'))
              .padding(8)
              .onClick(() => {
                this.deleteLocalTrack(song);
              })
          }
          .width('100%')
        }, (song: SongMeta) => song.song_id)
      }
    }
    .width('100%')
  }

  @Builder
  private queueTab() {
    Column({ space: 6 }) {
      Row() {
        Text(`队列 · ${this.queue.length} 首`)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .layoutWeight(1)
        if (this.queue.length > 0) {
          Text('清空')
            .fontSize(13)
            .fontColor($r('app.color.love_rose'))
            .onClick(() => {
              this.clearQueue();
            })
        }
      }
      .width('100%')

      if (this.queue.length === 0) {
        Text('队列为空，在搜索、榜单或历史中添加歌曲')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .padding(12)
      } else {
        ForEach(this.queue, (song: SongMeta, index: number) => {
          Row({ space: 8 }) {
            Text(`${index + 1}`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
              .width(22)
              .textAlign(TextAlign.Center)
            Column() {
              this.songRow(song, false)
            }
            .layoutWeight(1)
            Text('⊖')
              .fontSize(20)
              .fontColor($r('app.color.love_rose'))
              .width(32)
              .height(32)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.removeQueue(index);
              })
          }
          .width('100%')
        }, (song: SongMeta, index: number) => `${index}-${song.song_id}`)
      }
    }
    .width('100%')
  }

  build() {
    Column() {
      PageHeader({ title: '一起听' })
      Scroll() {
        Column({ space: 12 }) {
          LoveErrorBanner({ message: this.error })
          if (this.message.length > 0) {
            LoveErrorBanner({ message: this.message })
          }
          if (this.loading) {
            LoveLoadingView()
          } else if (this.currentSongId.length === 0 && !this.connected && this.error.length > 0) {
            LoveErrorView({
              message: this.error,
              onRetry: () => {
                this.loadState(true);
              }
            })
          } else {
            this.nowPlayingCard()
            this.lyricPanel()
            if (this.loginPanelForced) {
              this.neteaseLoginCard()
            }
            this.libraryTabs()
            if (this.activeTab === 0) {
              this.searchTab()
            } else if (this.activeTab === 1) {
              this.toplistTab()
            } else if (this.activeTab === 2) {
              this.historyTab()
            } else if (this.activeTab === 3) {
              this.localTab()
            } else {
              this.queueTab()
            }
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
