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

import { Ids } from '../core/ChatCrypto';
import { StrokeSeg } from '../core/Format';

export const STROKE_BOARD_WIDTH: number = 320;
export const STROKE_BOARD_HEIGHT: number = 200;
const LOGICAL_WIDTH = 960;
const ERASER_COLOR = '#FFFFFF';

export class StrokeBoardBridge {
  private context: CanvasRenderingContext2D | null = null;

  setContext(context: CanvasRenderingContext2D): void {
    this.context = context;
  }

  exportDataUrl(): string {
    if (this.context === null) {
      return '';
    }
    try {
      return this.context.toDataURL('image/png');
    } catch (error) {
      return '';
    }
  }
}

@Component
export struct StrokeBoard {
  @Prop @Watch('onSegmentsChanged') segments: StrokeSeg[] = [];
  @Prop canPaint: boolean = false;
  @Prop brushColor: string = '#1E293B';
  @Prop brushSize: number = 12;
  @Prop eraser: boolean = false;
  @Prop readOnlyLabel: string = '';
  @Prop @Watch('onCursorChanged') cursorX: number = -1;
  @Prop @Watch('onCursorChanged') cursorY: number = -1;
  bridge: StrokeBoardBridge | null = null;
  onBatch: (segs: StrokeSeg[]) => Promise<boolean> = () => Promise.resolve(false);
  onCursor: (x: number, y: number, leave: boolean) => void = () => {
  };

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  private active: boolean = false;
  private currentSid: string = '';
  private lastX: number = 0;
  private lastY: number = 0;
  private moved: boolean = false;
  private pending: StrokeSeg[] = [];
  private inFlightBatches: StrokeSeg[][] = [];
  private flushTimer: number = -1;

  aboutToDisappear(): void {
    if (this.flushTimer !== -1) {
      clearTimeout(this.flushTimer);
      this.flushTimer = -1;
    }
  }

  onSegmentsChanged(): void {
    this.drawAll();
  }

  onCursorChanged(): void {
    this.drawAll();
  }

  private normalizeX(x: number): number {
    return Math.max(0, Math.min(1, x / STROKE_BOARD_WIDTH));
  }

  private normalizeY(y: number): number {
    return Math.max(0, Math.min(1, y / STROKE_BOARD_HEIGHT));
  }

  private handleTouch(event: TouchEvent): void {
    const touches = event.touches;
    const type = event.type;
    if (type === TouchType.Down) {
      if (!this.canPaint || touches.length === 0) {
        return;
      }
      const x = this.normalizeX(touches[0].x);
      const y = this.normalizeY(touches[0].y);
      this.active = true;
      this.currentSid = Ids.next();
      this.lastX = x;
      this.lastY = y;
      this.moved = false;
      this.onCursor(x, y, false);
      return;
    }
    if (type === TouchType.Move) {
      if (!this.active || !this.canPaint || touches.length === 0) {
        return;
      }
      const nx = this.normalizeX(touches[0].x);
      const ny = this.normalizeY(touches[0].y);
      const dx = nx - this.lastX;
      const dy = ny - this.lastY;
      if (Math.sqrt(dx * dx + dy * dy) < 0.0015) {
        return;
      }
      const seg: StrokeSeg = {
        sid: this.currentSid,
        x0: this.lastX,
        y0: this.lastY,
        x1: nx,
        y1: ny,
        color: this.eraser ? ERASER_COLOR : this.brushColor,
        size: this.brushSize
      };
      if (this.eraser) {
        seg.eraser = true;
      }
      this.pending.push(seg);
      this.moved = true;
      this.drawSeg(seg);
      this.lastX = nx;
      this.lastY = ny;
      this.onCursor(nx, ny, false);
      this.scheduleFlush();
      return;
    }
    if (type === TouchType.Up || type === TouchType.Cancel) {
      if (!this.active) {
        return;
      }
      if (!this.moved) {
        const dot: StrokeSeg = {
          sid: this.currentSid,
          x0: this.lastX,
          y0: this.lastY,
          x1: this.lastX,
          y1: this.lastY,
          color: this.eraser ? ERASER_COLOR : this.brushColor,
          size: this.brushSize
        };
        if (this.eraser) {
          dot.eraser = true;
        }
        this.pending.push(dot);
        this.drawSeg(dot);
      }
      this.active = false;
      this.flush();
      this.onCursor(this.lastX, this.lastY, false);
    }
  }

  private scheduleFlush(): void {
    if (this.flushTimer !== -1) {
      return;
    }
    this.flushTimer = setTimeout(() => {
      this.flushTimer = -1;
      this.flush();
    }, 60);
  }

  private flush(): void {
    if (this.flushTimer !== -1) {
      clearTimeout(this.flushTimer);
      this.flushTimer = -1;
    }
    if (this.pending.length === 0) {
      return;
    }
    const batch = this.pending.slice();
    this.pending = [];
    this.inFlightBatches.push(batch);
    let delivery: Promise<boolean> = Promise.resolve(false);
    try {
      delivery = this.onBatch(batch);
    } catch (error) {
      this.removeInFlightBatch(batch, true);
      return;
    }
    delivery.then((accepted: boolean) => {
      if (accepted) {
        this.removeInFlightBatch(batch, false);
      } else {
        this.removeInFlightBatch(batch, true);
      }
    }).catch(() => {
      this.removeInFlightBatch(batch, true);
    });
  }

  private removeInFlightBatch(batch: StrokeSeg[], redraw: boolean): void {
    const index = this.inFlightBatches.indexOf(batch);
    if (index !== -1) {
      this.inFlightBatches.splice(index, 1);
    }
    if (redraw) {
      this.drawAll();
    }
  }

  private drawAll(): void {
    if (!this.ready) {
      return;
    }
    const ctx = this.context;
    ctx.clearRect(0, 0, STROKE_BOARD_WIDTH, STROKE_BOARD_HEIGHT);
    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, STROKE_BOARD_WIDTH, STROKE_BOARD_HEIGHT);
    for (const seg of this.segments) {
      this.drawSeg(seg);
    }
    for (const batch of this.inFlightBatches) {
      for (const seg of batch) {
        this.drawSeg(seg);
      }
    }
    for (const seg of this.pending) {
      this.drawSeg(seg);
    }
    if (this.cursorX >= 0 && this.cursorY >= 0) {
      ctx.beginPath();
      ctx.arc(this.cursorX * STROKE_BOARD_WIDTH, this.cursorY * STROKE_BOARD_HEIGHT, 4, 0, Math.PI * 2);
      ctx.fillStyle = '#FF5C8A';
      ctx.fill();
    }
  }

  private drawSeg(seg: StrokeSeg): void {
    if (!this.ready) {
      return;
    }
    const ctx = this.context;
    const x0 = seg.x0 * STROKE_BOARD_WIDTH;
    const y0 = seg.y0 * STROKE_BOARD_HEIGHT;
    const x1 = seg.x1 * STROKE_BOARD_WIDTH;
    const y1 = seg.y1 * STROKE_BOARD_HEIGHT;
    const width = Math.max(1.5, seg.size * (STROKE_BOARD_WIDTH / LOGICAL_WIDTH));
    const color = seg.eraser === true ? ERASER_COLOR : seg.color;
    const dist = Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    ctx.strokeStyle = color;
    ctx.fillStyle = color;
    ctx.lineWidth = width;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    if (dist < 0.6) {
      ctx.beginPath();
      ctx.arc(x0, y0, width / 2, 0, Math.PI * 2);
      ctx.fill();
      return;
    }
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    ctx.lineTo(x1, y1);
    ctx.stroke();
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Canvas(this.context)
        .width(STROKE_BOARD_WIDTH)
        .height(STROKE_BOARD_HEIGHT)
        .backgroundColor('#FFFFFF')
        .onReady(() => {
          this.ready = true;
          if (this.bridge !== null) {
            this.bridge.setContext(this.context);
          }
          this.drawAll();
        })
        .onTouch((event: TouchEvent) => {
          this.handleTouch(event);
        })
      if (!this.canPaint && this.readOnlyLabel.length > 0) {
        Text(this.readOnlyLabel)
          .fontSize(12)
          .fontColor('#CCFFFFFF')
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .backgroundColor('#66000000')
          .borderRadius(10)
          .margin(8)
      }
    }
    .width(STROKE_BOARD_WIDTH)
    .height(STROKE_BOARD_HEIGHT)
    .borderRadius(14)
    .border({ width: 1, color: $r('app.color.love_outline') })
    .clip(true)
  }
}
