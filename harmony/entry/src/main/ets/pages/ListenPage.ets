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
import { QueryParam } from '../net/ApiClient';
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { AvPlayerEngine, MediaService } from '../net/MediaService';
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
} from '../core/Format';
import {
  AppIcon,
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
  @State neteaseLoggedIn: boolean = false;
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
  private active: boolean = false;
  private lastAppliedSeq: number = -1;
  private lastCurrent: ListenCurrent | null = null;
  private lastCurrentReceivedAt: number = 0;
  private loadedSongId: string = '';
  private loadingSongId: string = '';
  private preparedSongId: string = '';
  private durationSongId: string = '';
  private pendingPlayWhenReady: boolean = false;
  private sliderDragging: boolean = false;
  private stalledTicks: number = 0;
  private lastEnginePosition: number = -1;
  private completedSyncTimer: number = -1;
  private actionSyncTimer: number = -1;
  private urlCache: Map<string, SongUrlCacheEntry> = new Map<string, SongUrlCacheEntry>();
  private currentFd: number = -1;
  private currentFdGeneration: number = -1;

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
    this.tickTimer = setInterval(() => {
      this.onTick();
    }, 500);
    this.start();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.stateGeneration += 1;
    this.loadGeneration += 1;
    this.resolving = false;
    this.loadedSongId = '';
    this.loadingSongId = '';
    this.preparedSongId = '';
    this.pendingPlayWhenReady = false;
    this.playing = false;
    this.lastCurrent = null;
    this.lastCurrentReceivedAt = 0;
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
    if (this.completedSyncTimer !== -1) {
      clearTimeout(this.completedSyncTimer);
      this.completedSyncTimer = -1;
    }
    if (this.actionSyncTimer !== -1) {
      clearTimeout(this.actionSyncTimer);
      this.actionSyncTimer = -1;
    }
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
    this.stopEngine();
  }

  private closeFd(fd: number): void {
    if (fd < 0) {
      return;
    }
    try {
      fileIo.closeSync(fd);
    } catch (error) {
      // Descriptor already closed.
    }
  }

  private async stopEngine(): Promise<void> {
    const fd = this.currentFd;
    this.currentFd = -1;
    this.currentFdGeneration = -1;
    try {
      await this.engine.release();
    } catch (error) {
      // Player already released.
    } finally {
      this.closeFd(fd);
    }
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

  private computeCurrentTarget(songId: string, current: ListenCurrent, receivedAt: number): number {
    const elapsed = current.paused ? 0 : Math.max(0, Date.now() - receivedAt);
    let target = current.position_ms + elapsed;
    if (this.durationSongId === songId && this.durationMs > 0 && target > this.durationMs) {
      target = this.durationMs;
    }
    return Math.max(0, target);
  }

  private isPreparedCurrentSong(): boolean {
    return this.active && !this.resolving && this.currentSongId.length > 0 &&
      this.loadedSongId === this.currentSongId && this.preparedSongId === this.currentSongId;
  }

  private setupEngine(): void {
    this.engine.onPrepared = (preparedDuration: number) => {
      if (!this.active) {
        return;
      }
      const songId = this.loadingSongId.length > 0 ? this.loadingSongId : this.loadedSongId;
      if (!this.resolving || songId.length === 0 || songId !== this.currentSongId ||
        this.loadedSongId !== songId) {
        return;
      }
      this.resolving = false;
      this.loadingSongId = '';
      this.preparedSongId = songId;
      if (preparedDuration > 0) {
        this.durationMs = preparedDuration;
        this.durationSongId = songId;
      }
      const current = this.lastCurrent;
      let target = Math.max(0, this.positionMs);
      let shouldPlay = this.pendingPlayWhenReady;
      if (current !== null && (current.song_id ?? '') === songId) {
        target = this.computeCurrentTarget(songId, current, this.lastCurrentReceivedAt);
        shouldPlay = !current.paused;
        this.roomPaused = current.paused;
      }
      this.pendingPlayWhenReady = shouldPlay;
      this.positionMs = target;
      if (!this.sliderDragging) {
        this.sliderValue = target;
      }
      this.updateLyricIndex(target);
      this.engine.seek(target);
      if (shouldPlay) {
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
      if (!this.isPreparedCurrentSong()) {
        return;
      }
      this.positionMs = ms;
      if (!this.sliderDragging) {
        this.sliderValue = ms;
      }
      this.stalledTicks = 0;
      this.updateLyricIndex(ms);
    };
    this.engine.onCompleted = () => {
      if (!this.isPreparedCurrentSong()) {
        return;
      }
      this.playing = false;
      const payload: NextPayload = { expected_song_id: this.currentSongId };
      if (this.socket !== null) {
        this.socket.sendFrame('NEXT', payload);
      }
      if (this.completedSyncTimer !== -1) {
        clearTimeout(this.completedSyncTimer);
      }
      this.completedSyncTimer = setTimeout(() => {
        this.completedSyncTimer = -1;
        if (this.active) {
          this.loadState(false);
        }
      }, 250);
    };
    this.engine.onError = () => {
      if (!this.active) {
        return;
      }
      this.loadGeneration += 1;
      this.playing = false;
      this.resolving = false;
      this.loadedSongId = '';
      this.loadingSongId = '';
      this.preparedSongId = '';
      this.stalledTicks = 0;
      this.stopEngine();
      this.message = '播放失败，正在重新同步…';
      if (this.retryTimer !== -1) {
        clearTimeout(this.retryTimer);
      }
      this.retryTimer = setTimeout(() => {
        this.retryTimer = -1;
        if (this.active) {
          this.loadState(true);
        }
      }, 3000);
    };
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/listen/ws'));
    socket.onOpen = () => {
      if (!this.active) {
        return;
      }
      this.connected = true;
      this.loadState(true);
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

  private async start(): Promise<void> {
    await this.loadState(true);
    if (this.active) {
      this.loading = false;
    }
  }

  private applyPartners(partners: ListenPartner[]): void {
    this.partners = partners;
    let loggedIn = false;
    for (const partner of partners) {
      if (partner.user_uid === this.selfUid && partner.netease_logged_in) {
        loggedIn = true;
      }
    }
    this.neteaseLoggedIn = loggedIn;
  }

  private async loadState(force: boolean): Promise<void> {
    if (!this.active) {
      return;
    }
    const generation = this.stateGeneration + 1;
    this.stateGeneration = generation;
    try {
      const state = await AppEnv.getInstance().api.get<ListenState>('/cottage/listen/state');
      const receivedAt = Date.now();
      if (!this.active || generation !== this.stateGeneration) {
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
        this.lastCurrentReceivedAt = 0;
        this.currentSongId = '';
        this.currentTitle = '';
        this.currentArtist = '';
        this.currentAlbum = '';
        this.currentCover = '';
        this.durationMs = 0;
        this.durationSongId = '';
        this.loadGeneration += 1;
        this.resolving = false;
        this.loadedSongId = '';
        this.loadingSongId = '';
        this.preparedSongId = '';
        this.pendingPlayWhenReady = false;
        this.roomPaused = true;
        this.playing = false;
        this.positionMs = 0;
        this.sliderValue = 0;
        this.engine.pause();
        this.stopEngine();
        return;
      }
      this.applyCurrent(state.current, false, receivedAt);
    } catch (loadError) {
      if (this.active && generation === this.stateGeneration) {
        this.error = ApiError.describe(loadError as Object);
      }
    }
  }

  private updateSongMeta(songId: string, meta: SongMeta | null | undefined): void {
    if (meta === null || meta === undefined) {
      return;
    }
    this.currentTitle = meta.name;
    this.currentArtist = meta.artists !== null && meta.artists !== undefined ? meta.artists.join(' / ') : '';
    this.currentAlbum = meta.album ?? '';
    this.currentCover = meta.cover_url ?? '';
    if (meta.duration_ms !== null && meta.duration_ms !== undefined && meta.duration_ms > 0) {
      this.durationMs = meta.duration_ms;
      this.durationSongId = songId;
    }
  }

  private applyCurrent(current: ListenCurrent, forceReload: boolean, serverReceivedAt: number = Date.now()): void {
    if (!this.active) {
      return;
    }
    this.lastCurrent = current;
    this.lastCurrentReceivedAt = serverReceivedAt;
    const songId = current.song_id ?? '';
    if (songId.length === 0) {
      return;
    }
    if (this.currentSongId !== songId) {
      const hadOldEngineSong = this.loadedSongId.length > 0 || this.loadingSongId.length > 0 ||
        this.preparedSongId.length > 0;
      this.currentSongId = songId;
      if (this.durationSongId !== songId) {
        this.durationMs = 0;
        this.durationSongId = '';
      }
      this.playing = false;
      this.resolving = false;
      this.pendingPlayWhenReady = false;
      this.stalledTicks = 0;
      this.lastEnginePosition = -1;
      this.engine.pause();
      if (hadOldEngineSong) {
        this.stopEngine();
      }
      this.loadedSongId = '';
      this.loadingSongId = '';
      this.preparedSongId = '';
      this.loadGeneration += 1;
      this.loadLyric(songId);
    }
    this.roomPaused = current.paused;
    this.updateSongMeta(songId, current.song_meta);
    const target = this.computeCurrentTarget(songId, current, serverReceivedAt);
    this.positionMs = target;
    this.updateLyricIndex(target);
    if (!this.sliderDragging) {
      this.sliderValue = target;
    }
    if (this.resolving && this.loadingSongId === songId) {
      this.pendingPlayWhenReady = !current.paused;
      if (current.paused) {
        this.engine.pause();
      }
      return;
    }
    if (this.loadedSongId === songId && this.preparedSongId === songId && !forceReload && !this.resolving) {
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
        if (!this.engine.isPlaying()) {
          this.engine.play();
        }
        this.playing = true;
      }
      return;
    }
    this.loadAndPlay(songId, current.song_meta, !current.paused);
  }

  private async loadAndPlay(songId: string, meta: SongMeta | null | undefined,
    shouldPlay: boolean): Promise<void> {
    if (!this.active) {
      return;
    }
    if (this.resolving && this.loadingSongId === songId) {
      this.pendingPlayWhenReady = shouldPlay;
      if (!shouldPlay) {
        this.engine.pause();
      }
      return;
    }
    this.loadGeneration += 1;
    const generation = this.loadGeneration;
    this.engine.pause();
    this.loadingSongId = songId;
    this.resolving = true;
    this.preparedSongId = '';
    this.loadedSongId = '';
    this.pendingPlayWhenReady = shouldPlay;
    this.playing = false;
    if (this.durationSongId !== songId) {
      this.durationMs = 0;
      this.durationSongId = '';
    }
    if (meta !== null && meta !== undefined) {
      this.updateSongMeta(songId, meta);
    }
    await this.stopEngine();
    if (!this.active || generation !== this.loadGeneration) {
      return;
    }
    const url = await this.resolveSongUrl(songId);
    if (!this.active || generation !== this.loadGeneration) {
      return;
    }
    if (url.length === 0) {
      this.resolving = false;
      this.loadingSongId = '';
      this.loadedSongId = '';
      this.preparedSongId = '';
      this.message = '该歌曲暂无可用音源，或需要登录网易云';
      return;
    }
    this.loadedSongId = songId;
    if (this.isDirectRemote(url)) {
      try {
        await this.engine.loadUrl(url);
      } catch (error) {
        if (this.active && generation === this.loadGeneration) {
          this.resolving = false;
          this.loadingSongId = '';
          this.loadedSongId = '';
          this.preparedSongId = '';
          this.message = '该歌曲暂无可用音源，或需要登录网易云';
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
    if (!this.active || generation !== this.loadGeneration) {
      return;
    }
    if (localPath === null || localPath.length === 0) {
      this.resolving = false;
      this.loadingSongId = '';
      this.loadedSongId = '';
      this.preparedSongId = '';
      this.message = '无法加载音频文件，请稍后重试';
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
        throw new Error('无法读取音频文件信息');
      }
      if (!this.active || generation !== this.loadGeneration) {
        fileIo.closeSync(file.fd);
        openedFd = -1;
        return;
      }
      this.currentFd = file.fd;
      this.currentFdGeneration = generation;
      openedFd = -1;
      let loadFailed = false;
      try {
        await this.engine.loadFileDescriptor(file.fd, fileSize);
      } catch (loadError) {
        loadFailed = true;
      }
      if (loadFailed || !this.active || generation !== this.loadGeneration) {
        if (this.currentFd === file.fd && this.currentFdGeneration === generation) {
          this.currentFd = -1;
          this.currentFdGeneration = -1;
          this.closeFd(file.fd);
        }
        if (loadFailed && this.active && generation === this.loadGeneration) {
          this.resolving = false;
          this.loadingSongId = '';
          this.loadedSongId = '';
          this.preparedSongId = '';
          this.message = '无法打开音频文件，请稍后重试';
        }
        return;
      }
    } catch (error) {
      if (openedFd >= 0) {
        this.closeFd(openedFd);
      }
      if (this.active && generation === this.loadGeneration) {
        this.resolving = false;
        this.loadingSongId = '';
        this.loadedSongId = '';
        this.preparedSongId = '';
        this.message = '无法打开音频文件，请稍后重试';
      }
    }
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
      if (!this.active || this.currentSongId !== songId) {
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
      if (this.active && this.currentSongId === songId) {
        this.lyricKind = LYRIC_KIND_NONE;
        this.lyricLines = [];
      }
    } finally {
      if (this.active && this.currentSongId === songId) {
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
    if (!this.active) {
      return;
    }
    const songReady = this.isPreparedCurrentSong();
    if (songReady) {
      const duration = this.engine.currentDurationMs();
      if (duration > 0) {
        this.durationMs = duration;
        this.durationSongId = this.currentSongId;
      }
    }
    if (songReady && this.engine.isPlaying()) {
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
    if (!songReady || this.roomPaused || this.currentSongId.length === 0 || this.resolving) {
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
    if (!this.active) {
      return;
    }
    const type = frame.type;
    if (type === 'PING' || type === 'PONG') {
      return;
    }
    if (type === 'COOKIE_EXPIRED') {
      const payload = frame.payload as CookieExpiredPayload | null;
      if (payload !== null && payload.user_uid !== undefined && payload.user_uid === this.selfUid) {
        this.loginPanelForced = true;
        this.neteaseLoggedIn = false;
      }
      this.loadState(true);
      return;
    }
    if (type === 'LOGIN_OK') {
      this.loginPanelForced = false;
      this.neteaseLoggedIn = true;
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
    if (this.actionSyncTimer !== -1) {
      clearTimeout(this.actionSyncTimer);
    }
    this.actionSyncTimer = setTimeout(() => {
      this.actionSyncTimer = -1;
      if (this.active) {
        this.loadState(true);
      }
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
      if (!this.isPreparedCurrentSong()) {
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
    if (this.durationSongId === this.currentSongId && this.durationMs > 0) {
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
    const knownDuration = this.durationSongId === this.currentSongId && this.durationMs > 0
      ? this.durationMs : positionMs;
    const clamped = Math.max(0, Math.min(positionMs, knownDuration));
    this.positionMs = clamped;
    this.sliderValue = clamped;
    if (this.isPreparedCurrentSong()) {
      this.engine.seek(clamped);
    }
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
      if (!this.active) {
        return;
      }
      this.cookieDraft = '';
      this.loginPanelForced = false;
      this.neteaseLoggedIn = true;
      this.message = '网易云音乐已登录';
      await this.loadState(true);
    } catch (importError) {
      if (!this.active) {
        return;
      }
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
      const tid = song.song_id.startsWith('local:') ? song.song_id.slice(6) : song.song_id;
      await AppEnv.getInstance().api.delVoid(`/cottage/listen/local-tracks/${tid}`);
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
      if (error instanceof ApiError && error.kind === 'http' && error.status === 409) {
        this.loginPanelForced = true;
        this.message = '网易云音乐未登录，请先导入 Cookie';
      } else {
        this.message = ApiError.describe(error as Object);
      }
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
              AppIcon({ name: 'music', iconSize: 30, color: $r('app.color.love_primary'), strokeWidth: 1.7 })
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
          Stack() {
            AppIcon({ name: 'skip-back', iconSize: 23, color: $r('app.color.love_text'), strokeWidth: 1.9 })
          }
          .width(44)
          .height(44)
          .accessibilityText('上一首')
          .onClick(() => {
            this.sendPrev();
          })
          Column() {
            AppIcon({ name: this.playing ? 'pause' : 'play', iconSize: 25, color: Color.White, strokeWidth: 2.1, filled: !this.playing })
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
          Stack() {
            AppIcon({ name: 'skip-forward', iconSize: 23, color: $r('app.color.love_text'), strokeWidth: 1.9 })
          }
          .width(44)
          .height(44)
          .accessibilityText('下一首')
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
          AppIcon({ name: 'music', iconSize: 20, color: $r('app.color.love_secondary'), strokeWidth: 1.8 })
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
      Stack() {
        AppIcon({ name: 'play', iconSize: 16, color: $r('app.color.love_primary'), strokeWidth: 2, filled: true })
      }
      .width(32)
      .height(32)
      .borderRadius(16)
      .backgroundColor($r('app.color.love_surface_muted'))
      .accessibilityText('播放歌曲')
      .onClick(() => {
        this.playSong(song);
      })
      if (queueable) {
        Stack() {
          AppIcon({ name: 'plus', iconSize: 17, color: $r('app.color.love_primary'), strokeWidth: 2.1 })
        }
        .width(32)
        .height(32)
        .borderRadius(16)
        .backgroundColor($r('app.color.love_surface_muted'))
        .accessibilityText('加入播放队列')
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
                AppIcon({ name: 'lyrics', iconSize: 20, color: $r('app.color.love_secondary'), strokeWidth: 1.8 })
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
            if (!this.neteaseLoggedIn || this.loginPanelForced) {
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
