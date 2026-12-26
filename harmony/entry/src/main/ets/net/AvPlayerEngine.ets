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

import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';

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
      return null;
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
    const player = await this.ensurePlayer(generation);
    if (player === null || generation !== this.generation || loadId !== this.loadGeneration) {
      return;
    }
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const apply = (): void => {
      if (generation !== this.generation || loadId !== this.loadGeneration || this.player !== player) {
        return;
      }
      try {
        player.url = url;
      } catch (error) {
        this.onError();
      }
    };
    if (this.state === 'idle') {
      apply();
      return;
    }
    try {
      player.reset((err: BusinessError) => {
        if (this.player !== player || generation !== this.generation || loadId !== this.loadGeneration) {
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
    const player = await this.ensurePlayer(generation);
    if (player === null || generation !== this.generation || loadId !== this.loadGeneration) {
      return;
    }
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const descriptor: media.AVFileDescriptor = { fd: fd, offset: 0, length: length };
    const apply = (): void => {
      if (generation !== this.generation || loadId !== this.loadGeneration || this.player !== player) {
        return;
      }
      try {
        player.fdSrc = descriptor;
      } catch (error) {
        this.onError();
      }
    };
    if (this.state === 'idle') {
      apply();
      return;
    }
    try {
      player.reset((err: BusinessError) => {
        if (this.player !== player || generation !== this.generation || loadId !== this.loadGeneration) {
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
