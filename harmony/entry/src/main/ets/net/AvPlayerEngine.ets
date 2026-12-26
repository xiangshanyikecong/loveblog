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

  private async ensurePlayer(): Promise<media.AVPlayer> {
    if (this.player !== null) {
      return this.player;
    }
    const player = await media.createAVPlayer();
    if (this.player !== null) {
      return this.player;
    }
    this.player = player;
    this.state = 'idle';
    player.on('stateChange', (state: string, reason: media.StateChangeReason) => {
      if (this.player !== player) {
        return;
      }
      this.handleState(state);
    });
    player.on('timeUpdate', (ms: number) => {
      if (this.player !== player) {
        return;
      }
      this.onTime(ms);
    });
    player.on('error', (err: BusinessError) => {
      if (this.player !== player) {
        return;
      }
      this.state = 'error';
      this.onError();
    });
    return player;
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
    const player = await this.ensurePlayer();
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const apply = (): void => {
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
        if (this.player !== player) {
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
    const player = await this.ensurePlayer();
    this.pendingSurfaceId = surfaceId;
    this.pendingSeekMs = -1;
    this.pendingPlay = false;
    const descriptor: media.AVFileDescriptor = { fd: fd, offset: 0, length: length };
    const apply = (): void => {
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
        if (this.player !== player) {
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
    this.state = 'idle';
    this.pendingPlay = false;
    this.pendingSeekMs = -1;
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
