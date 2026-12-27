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

import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { AppEnv } from '../app/AppEnv';
import { ServerSettings } from '../app/ServerSettings';
import { Base64 } from '../core/Format';
import { UploadResult } from '../core/Format';

const MAX_IMAGE_DIMENSION = 1600;
const MAX_IMAGE_BYTES = 40 * 1024 * 1024;
const MAX_VIDEO_BYTES = 256 * 1024 * 1024;

export class PickedImage {
  bytes: ArrayBuffer;

  constructor(bytes: ArrayBuffer) {
    this.bytes = bytes;
  }
}

export class PickedVideo {
  bytes: ArrayBuffer;
  fileName: string;

  constructor(bytes: ArrayBuffer, fileName: string) {
    this.bytes = bytes;
    this.fileName = fileName;
  }
}

function shortHash(value: string): string {
  let hash = 2166136261;
  for (let i = 0; i < value.length; i++) {
    hash ^= value.charCodeAt(i);
    hash = Math.imul(hash, 16777619);
  }
  return (hash >>> 0).toString(16);
}

export class MediaService {
  private static pixelCache: Map<string, image.PixelMap> = new Map();
  private static pixelPending: Map<string, Promise<image.PixelMap | null>> = new Map();
  private static pixelOrder: string[] = [];
  private static cacheGeneration: number = 0;
  private static filePending: Map<string, Promise<string | null>> = new Map();
  private static readonly MAX_CACHED_PIXELS: number = 80;

  private static isServerUrl(url: string): boolean {
    const base = ServerSettings.mediaBase;
    if (base.length === 0) {
      return false;
    }
    return url === base || url.startsWith(base + '/') || url.startsWith(base + '?');
  }

  private static async pixelMapFromBytes(bytes: ArrayBuffer): Promise<image.PixelMap> {
    const source = image.createImageSource(bytes);
    try {
      return await source.createPixelMap();
    } finally {
      await source.release();
    }
  }

  private static async pixelMapFromDataUrl(dataUrl: string): Promise<image.PixelMap | null> {
    const comma = dataUrl.indexOf(',');
    if (comma < 0) {
      return null;
    }
    const encoded = dataUrl.slice(comma + 1);
    const decoded = Base64.decode(encoded);
    if (decoded.length === 0) {
      return null;
    }
    const bytes = decoded.buffer.slice(decoded.byteOffset, decoded.byteOffset + decoded.byteLength) as ArrayBuffer;
    try {
      return await MediaService.pixelMapFromBytes(bytes);
    } catch (error) {
      return null;
    }
  }

  static async loadPixelMap(path: string | null | undefined, preferThumb: boolean): Promise<image.PixelMap | null> {
    if (path === null || path === undefined || path.length === 0) {
      return null;
    }
    if (path.startsWith('data:image/')) {
      return MediaService.pixelMapFromDataUrl(path);
    }
    const cacheKey = `${ServerSettings.apiBase}|${preferThumb ? 't' : 'o'}|${path}`;
    const cached = MediaService.pixelCache.get(cacheKey);
    if (cached !== undefined) {
      return cached;
    }
    const pending = MediaService.pixelPending.get(cacheKey);
    if (pending !== undefined) {
      return pending;
    }
    const generation = MediaService.cacheGeneration;
    const task = MediaService.fetchPixelMap(path, preferThumb);
    MediaService.pixelPending.set(cacheKey, task);
    let result: image.PixelMap | null = null;
    try {
      result = await task;
    } finally {
      if (MediaService.pixelPending.get(cacheKey) === task) {
        MediaService.pixelPending.delete(cacheKey);
      }
    }
    if (result !== null && generation === MediaService.cacheGeneration) {
      MediaService.cachePixel(cacheKey, result);
    }
    return result;
  }

  private static async fetchPixelMap(path: string, preferThumb: boolean): Promise<image.PixelMap | null> {
    const candidates: string[] = [];
    if (preferThumb) {
      const thumb = ServerSettings.thumbnailPathPublic(path);
      if (thumb !== path) {
        candidates.push(thumb);
      }
    }
    candidates.push(path);
    for (const candidate of candidates) {
      const absolute = ServerSettings.mediaUrl(candidate);
      if (absolute.length === 0) {
        continue;
      }
      try {
        const bytes = await AppEnv.getInstance().api.getBinaryAbsolute(absolute, MediaService.isServerUrl(absolute));
        return await MediaService.pixelMapFromBytes(bytes);
      } catch (error) {
        // Try the next candidate (thumbnail fallback to original).
      }
    }
    return null;
  }

  private static cachePixel(cacheKey: string, pixelMap: image.PixelMap): void {
    if (MediaService.pixelCache.has(cacheKey)) {
      MediaService.pixelOrder = MediaService.pixelOrder.filter((key: string): boolean => key !== cacheKey);
    }
    MediaService.pixelCache.set(cacheKey, pixelMap);
    MediaService.pixelOrder.push(cacheKey);
    while (MediaService.pixelOrder.length > MediaService.MAX_CACHED_PIXELS) {
      const oldest = MediaService.pixelOrder.shift();
      if (oldest !== undefined) {
        MediaService.pixelCache.delete(oldest);
      }
    }
  }

  static evictPixelMapCache(): void {
    MediaService.cacheGeneration += 1;
    MediaService.pixelCache.clear();
    MediaService.pixelPending.clear();
    MediaService.pixelOrder = [];
  }

  private static async readUri(uri: string, maxBytes: number): Promise<ArrayBuffer> {
    const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = fileIo.statSync(file.fd);
      if (stat.size > maxBytes) {
        throw new Error('文件过大，无法上传');
      }
      const buffer = new ArrayBuffer(stat.size);
      const readLength = fileIo.readSync(file.fd, buffer);
      if (readLength < 0) {
        throw new Error('无法读取所选文件');
      }
      if (readLength === stat.size) {
        return buffer;
      }
      return buffer.slice(0, readLength);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private static async pickUris(mimeType: photoAccessHelper.PhotoViewMIMETypes, maxCount: number): Promise<string[]> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = mimeType;
    options.maxSelectNumber = maxCount;
    const picker = new photoAccessHelper.PhotoViewPicker();
    const result = await picker.select(options);
    return result.photoUris;
  }

  static async pickImages(maxCount: number = 1): Promise<PickedImage[]> {
    let uris: string[];
    try {
      uris = await MediaService.pickUris(photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE, maxCount);
    } catch (error) {
      return [];
    }
    const out: PickedImage[] = [];
    for (const uri of uris) {
      try {
        const bytes = await MediaService.readUri(uri, MAX_IMAGE_BYTES);
        out.push(new PickedImage(bytes));
      } catch (error) {
        // Skip unreadable selections; the caller keeps the rest.
      }
    }
    return out;
  }

  static async pickVideo(): Promise<PickedVideo | null> {
    let uris: string[];
    try {
      uris = await MediaService.pickUris(photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE, 1);
    } catch (error) {
      return null;
    }
    if (uris.length === 0) {
      return null;
    }
    try {
      const bytes = await MediaService.readUri(uris[0], MAX_VIDEO_BYTES);
      return new PickedVideo(bytes, `watch-${Date.now()}.mp4`);
    } catch (error) {
      return null;
    }
  }

  static async compressImage(source: ArrayBuffer): Promise<ArrayBuffer> {
    let sourceImage: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      sourceImage = image.createImageSource(source);
      const info = await sourceImage.getImageInfo();
      const longest = Math.max(info.size.width, info.size.height);
      if (longest > MAX_IMAGE_DIMENSION) {
        const scale = MAX_IMAGE_DIMENSION / longest;
        const width = Math.max(1, Math.round(info.size.width * scale));
        const height = Math.max(1, Math.round(info.size.height * scale));
        const decodeOptions: image.DecodingOptions = { desiredSize: { width: width, height: height } };
        pixelMap = await sourceImage.createPixelMap(decodeOptions);
      } else {
        pixelMap = await sourceImage.createPixelMap();
      }
      packer = image.createImagePacker();
      const packOptions: image.PackingOption = { format: 'image/jpeg', quality: 85 };
      return await packer.packing(pixelMap, packOptions);
    } catch (error) {
      return source;
    } finally {
      if (packer !== null) {
        await packer.release();
      }
      if (pixelMap !== null) {
        await pixelMap.release();
      }
      if (sourceImage !== null) {
        await sourceImage.release();
      }
    }
  }

  static async uploadImage(bytes: ArrayBuffer, path: string): Promise<UploadResult> {
    const compressed = await MediaService.compressImage(bytes);
    return AppEnv.getInstance().api.upload(path, compressed, 'upload.jpg', 'image/jpeg');
  }

  static async uploadVideo(video: PickedVideo): Promise<void> {
    await AppEnv.getInstance().api.uploadMultipartVoid(
      '/cottage/watch/sources/upload', video.bytes, video.fileName, 'video/mp4', 3600000
    );
  }

  static async cacheRemoteFile(absoluteUrl: string, withAuth: boolean): Promise<string | null> {
    if (absoluteUrl.length === 0) {
      return null;
    }
    const cacheDir = AppEnv.context().cacheDir;
    const targetPath = `${cacheDir}/love_${shortHash(absoluteUrl)}.bin`;
    try {
      if (fileIo.accessSync(targetPath)) {
        return targetPath;
      }
    } catch (error) {
      // Cache miss.
    }
    const pending = MediaService.filePending.get(targetPath);
    if (pending !== undefined) {
      return pending;
    }
    const task = MediaService.downloadCacheFile(absoluteUrl, withAuth, targetPath);
    MediaService.filePending.set(targetPath, task);
    try {
      return await task;
    } finally {
      if (MediaService.filePending.get(targetPath) === task) {
        MediaService.filePending.delete(targetPath);
      }
    }
  }

  private static async downloadCacheFile(absoluteUrl: string, withAuth: boolean, targetPath: string): Promise<string | null> {
    const tempPath = `${targetPath}.${Date.now()}.${Math.floor(Math.random() * 1000000)}.tmp`;
    try {
      const bytes = await AppEnv.getInstance().api.getBinaryAbsolute(absoluteUrl, withAuth);
      await MediaService.writeFile(tempPath, bytes);
      try {
        if (fileIo.accessSync(targetPath)) {
          fileIo.unlinkSync(targetPath);
        }
      } catch (removeError) {
        // Rename below still publishes the fresh file atomically.
      }
      fileIo.renameSync(tempPath, targetPath);
      return targetPath;
    } catch (error) {
      try {
        if (fileIo.accessSync(tempPath)) {
          fileIo.unlinkSync(tempPath);
        }
      } catch (cleanupError) {
        // Best-effort cleanup of the partial temporary file.
      }
      return null;
    }
  }

  static async writeFile(targetPath: string, bytes: ArrayBuffer): Promise<void> {
    const file = fileIo.openSync(targetPath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const written = fileIo.writeSync(file.fd, bytes);
      if (written !== bytes.byteLength) {
        throw new Error('incomplete file write');
      }
    } finally {
      fileIo.closeSync(file);
    }
  }
}

export { MediaService as Media };

export class AvPlayerEngine {
  onPrepared: (durationMs: number) => void = () => {
  };
  onCompleted: () => void = () => {
  };
  onError: () => void = () => {
  };
  onTime: (ms: number) => void = () => {
  };

  private player: media.AVPlayer | null = null;
  private state: string = 'idle';
  private pendingSurfaceId: string = '';
  private pendingSeekMs: number = -1;
  private pendingPlay: boolean = false;
  private playbackRate: number = 1;
  private generation: number = 0;
  private loadGeneration: number = 0;
  private creating: Promise<media.AVPlayer | null> | null = null;

  private async ensurePlayer(generation: number): Promise<media.AVPlayer | null> {
    if (this.player !== null) {
      return generation === this.generation ? this.player : null;
    }
    if (this.creating !== null) {
      return await this.creating;
    }
    if (generation !== this.generation) {
      return null;
    }
    const task = this.createPlayer(generation);
    this.creating = task;
    try {
      return await task;
    } finally {
      if (this.creating === task) {
        this.creating = null;
      }
    }
  }

  private async createPlayer(generation: number): Promise<media.AVPlayer | null> {
    let created: media.AVPlayer;
    try {
      created = await media.createAVPlayer();
    } catch (error) {
      if (generation !== this.generation) {
        return null;
      }
      throw new Error('无法初始化播放器');
    }
    if (generation !== this.generation || this.player !== null) {
      try {
        created.release((err: BusinessError) => {
        });
      } catch (error) {
        // Unadopted player is being torn down.
      }
      return null;
    }
    this.player = created;
    this.state = 'idle';
    created.on('stateChange', (state: string, reason: media.StateChangeReason) => {
      if (this.player !== created) {
        return;
      }
      this.handleState(state);
    });
    created.on('timeUpdate', (ms: number) => {
      if (this.player !== created) {
        return;
      }
      this.onTime(ms);
    });
    created.on('error', (err: BusinessError) => {
      if (this.player !== created) {
        return;
      }
      this.state = 'error';
      this.onError();
    });
    return created;
  }

  private playbackSpeed(): media.PlaybackSpeed {
    const rate = this.playbackRate;
    if (rate <= 0.875) {
      return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
    }
    if (rate <= 1.125) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
    }
    if (rate <= 1.5) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
    }
    if (rate <= 1.875) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
    }
    return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
  }

  private applyPlaybackRate(player: media.AVPlayer): void {
    if (this.state !== 'prepared' && this.state !== 'playing' &&
      this.state !== 'paused' && this.state !== 'completed') {
      return;
    }
    try {
      player.setSpeed(this.playbackSpeed());
    } catch (error) {
      // Some codecs reject speed changes; keep the current rate.
    }
  }

  setPlaybackRate(rate: number): void {
    if (!Number.isFinite(rate) || rate <= 0) {
      return;
    }
    this.playbackRate = rate;
    const player = this.player;
    if (player !== null) {
      this.applyPlaybackRate(player);
    }
  }

  private handleState(state: string): void {
    this.state = state;
    const player = this.player;
    if (player === null) {
      return;
    }
    if (state === 'initialized') {
      if (this.pendingSurfaceId.length > 0) {
        try {
          player.surfaceId = this.pendingSurfaceId;
        } catch (error) {
          // Surface is unavailable; audio-only playback still works.
        }
      }
      player.prepare((err: BusinessError) => {
        if (this.player !== player) {
          return;
        }
        if (err && err.code) {
          this.onError();
        }
      });
    } else if (state === 'prepared') {
      this.applyPlaybackRate(player);
      this.onPrepared(player.duration > 0 ? player.duration : 0);
      if (this.pendingSeekMs >= 0) {
        const target = this.pendingSeekMs;
        this.pendingSeekMs = -1;
        player.seek(target);
      }
      if (this.pendingPlay) {
        this.pendingPlay = false;
        this.startPlayback();
      }
    } else if (state === 'completed') {
      this.onCompleted();
    } else if (state === 'error') {
      this.onError();
    }
  }

  private startPlayback(): void {
    const player = this.player;
    if (player === null) {
      return;
    }
    try {
      player.play((err: BusinessError) => {
        if (this.player !== player) {
          return;
        }
        if (err && err.code) {
          this.onError();
        }
      });
    } catch (error) {
      this.onError();
    }
  }

  async loadUrl(url: string, surfaceId: string = ''): Promise<void> {
    if (url.length === 0) {
      return;
    }
    const generation = this.generation;
    const loadId = ++this.loadGeneration;
    let player: media.AVPlayer | null = null;
    try {
      player = await this.ensurePlayer(generation);
    } catch (error) {
      if (generation === this.generation && loadId === this.loadGeneration) {
        this.onError();
      }
      return;
    }
    if (player === null || generation !== this.generation || loadId !== this.loadGeneration) {
      return;
    }
    const activePlayer = player;
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const apply = (): void => {
      if (generation !== this.generation || loadId !== this.loadGeneration || this.player !== activePlayer) {
        return;
      }
      try {
        activePlayer.url = url;
      } catch (error) {
        this.onError();
      }
    };
    if (this.state === 'idle') {
      apply();
      return;
    }
    try {
      activePlayer.reset((err: BusinessError) => {
        if (this.player !== activePlayer || generation !== this.generation || loadId !== this.loadGeneration) {
          return;
        }
        if (err && err.code) {
          this.onError();
          return;
        }
        apply();
      });
    } catch (error) {
      this.onError();
    }
  }

  async loadFileDescriptor(fd: number, length: number, surfaceId: string = ''): Promise<void> {
    const generation = this.generation;
    const loadId = ++this.loadGeneration;
    let player: media.AVPlayer | null = null;
    try {
      player = await this.ensurePlayer(generation);
    } catch (error) {
      if (generation === this.generation && loadId === this.loadGeneration) {
        this.onError();
      }
      return;
    }
    if (player === null || generation !== this.generation || loadId !== this.loadGeneration) {
      return;
    }
    const activePlayer = player;
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const descriptor: media.AVFileDescriptor = { fd: fd, offset: 0, length: length };
    const apply = (): void => {
      if (generation !== this.generation || loadId !== this.loadGeneration || this.player !== activePlayer) {
        return;
      }
      try {
        activePlayer.fdSrc = descriptor;
      } catch (error) {
        this.onError();
      }
    };
    if (this.state === 'idle') {
      apply();
      return;
    }
    try {
      activePlayer.reset((err: BusinessError) => {
        if (this.player !== activePlayer || generation !== this.generation || loadId !== this.loadGeneration) {
          return;
        }
        if (err && err.code) {
          this.onError();
          return;
        }
        apply();
      });
    } catch (error) {
      this.onError();
    }
  }

  play(): void {
    if (this.state === 'prepared' || this.state === 'paused' || this.state === 'completed') {
      if (this.state === 'completed') {
        const player = this.player;
        if (player !== null) {
          player.seek(0);
        }
      }
      this.startPlayback();
      return;
    }
    this.pendingPlay = true;
  }

  pause(): void {
    this.pendingPlay = false;
    const player = this.player;
    if (player === null || this.state !== 'playing') {
      return;
    }
    try {
      player.pause((err: BusinessError) => {
        if (this.player !== player) {
          return;
        }
        if (err && err.code) {
          this.onError();
        }
      });
    } catch (error) {
      this.onError();
    }
  }

  seek(ms: number): void {
    const target = Math.max(0, Math.round(ms));
    const player = this.player;
    if (player === null || (this.state !== 'prepared' && this.state !== 'playing' &&
      this.state !== 'paused' && this.state !== 'completed')) {
      this.pendingSeekMs = target;
      return;
    }
    try {
      player.seek(target);
    } catch (error) {
      this.pendingSeekMs = target;
    }
  }

  async release(): Promise<void> {
    const player = this.player;
    this.player = null;
    this.generation += 1;
    this.loadGeneration += 1;
    this.creating = null;
    this.state = 'idle';
    this.pendingPlay = false;
    this.pendingSeekMs = -1;
    this.pendingSurfaceId = '';
    if (player === null) {
      return;
    }
    try {
      player.off('stateChange');
      player.off('timeUpdate');
      player.off('error');
      player.release((err: BusinessError) => {
      });
    } catch (error) {
      // Player already released.
    }
  }

  currentPositionMs(): number {
    const player = this.player;
    if (player === null || player.currentTime < 0) {
      return 0;
    }
    return player.currentTime;
  }

  currentDurationMs(): number {
    const player = this.player;
    if (player === null || player.duration < 0) {
      return 0;
    }
    return player.duration;
  }

  isPlaying(): boolean {
    return this.state === 'playing';
  }
}
