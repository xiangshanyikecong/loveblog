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

import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CookieJar } from '../app/CookieJar';
import { ServerSettings } from '../app/ServerSettings';
import { WsEnvelope } from '../core/Models';

export class SocketFrame {
  type: string;
  payload: Object | null;
  event_seq: number | null;
  origin_uid: string | null;

  constructor(type: string, payload: Object | null, eventSeq: number | null, originUid: string | null) {
    this.type = type;
    this.payload = payload;
    this.event_seq = eventSeq;
    this.origin_uid = originUid;
  }
}

type SocketHeaders = Record<string, string>;

interface OutgoingFrame {
  type: string;
  payload?: Object;
}

export class CottageSocket {
  onOpen: (() => void) | null = null;
  onFrame: ((frame: SocketFrame) => void) | null = null;
  onClose: ((code: number) => void) | null = null;
  onError: (() => void) | null = null;

  private readonly urlProvider: () => string;
  private ws: webSocket.WebSocket | null = null;
  private opened: boolean = false;
  private manualClose: boolean = false;
  private reconnectAttempts: number = 0;
  private pingTimer: number = -1;
  private reconnectTimer: number = -1;
  private lastActivityAt: number = 0;

  constructor(urlProvider: () => string) {
    this.urlProvider = urlProvider;
  }

  connect(): void {
    this.manualClose = false;
    this.openSocket();
  }

  isConnected(): boolean {
    return this.opened;
  }

  private openSocket(): void {
    if (this.manualClose) {
      return;
    }
    const url = this.urlProvider();
    if (url.length === 0) {
      this.notifyError();
      return;
    }
    const ws = webSocket.createWebSocket();
    this.ws = ws;
    this.opened = false;
    ws.on('open', (err: BusinessError, value: Object) => {
      if (this.ws !== ws) {
        return;
      }
      if (err && err.code) {
        this.handleFailure(ws);
        return;
      }
      this.opened = true;
      this.reconnectAttempts = 0;
      this.lastActivityAt = Date.now();
      this.startPing();
      const handler = this.onOpen;
      if (handler !== null) {
        handler();
      }
    });
    ws.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
      if (this.ws !== ws || typeof value !== 'string') {
        return;
      }
      this.handleText(value);
    });
    ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      if (this.ws !== ws) {
        return;
      }
      this.cleanupSocket();
      const code = value !== undefined && value !== null ? value.code : 0;
      const handler = this.onClose;
      if (handler !== null) {
        handler(code);
      }
      if (!this.manualClose && code !== 4401 && code !== 4403) {
        this.scheduleReconnect();
      }
    });
    ws.on('error', (err: BusinessError) => {
      if (this.ws !== ws) {
        return;
      }
      this.handleFailure(ws);
    });
    const headers: SocketHeaders = {
      'User-Agent': 'LoveJournal-HarmonyOS/0.1.0'
    };
    const cookie = CookieJar.headerFor(ServerSettings.apiBase);
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    const options: webSocket.WebSocketRequestOptions = { header: headers };
    ws.connect(url, options, (err: BusinessError, value: boolean) => {
      if (this.ws !== ws) {
        return;
      }
      if (err && err.code) {
        this.handleFailure(ws);
      }
    });
  }

  private handleFailure(ws: webSocket.WebSocket): void {
    if (this.ws !== ws) {
      return;
    }
    this.cleanupSocket();
    this.notifyError();
    const closeHandler = this.onClose;
    if (closeHandler !== null) {
      closeHandler(0);
    }
    if (!this.manualClose) {
      this.scheduleReconnect();
    }
  }

  private notifyError(): void {
    const handler = this.onError;
    if (handler !== null) {
      handler();
    }
  }

  private handleText(text: string): void {
    this.lastActivityAt = Date.now();
    let envelope: WsEnvelope;
    try {
      envelope = JSON.parse(text) as WsEnvelope;
    } catch (error) {
      return;
    }
    const type = envelope.type;
    if (type === undefined || type === null || type.length === 0 || type === 'PONG') {
      return;
    }
    const payload = envelope.payload !== undefined && envelope.payload !== null ? envelope.payload : null;
    const eventSeq = envelope.event_seq !== undefined && envelope.event_seq !== null ? envelope.event_seq : null;
    const originUid = envelope.origin_uid !== undefined && envelope.origin_uid !== null ? envelope.origin_uid : null;
    const frame = new SocketFrame(type, payload, eventSeq, originUid);
    const handler = this.onFrame;
    if (handler !== null) {
      handler(frame);
    }
  }

  private startPing(): void {
    if (this.pingTimer !== -1) {
      clearInterval(this.pingTimer);
    }
    this.pingTimer = setInterval(() => {
      if (!this.opened) {
        return;
      }
      if (this.lastActivityAt > 0 && Date.now() - this.lastActivityAt > 60000) {
        const ws = this.ws;
        if (ws !== null) {
          this.handleFailure(ws);
        }
        return;
      }
      this.sendFrame('PING', null);
    }, 25000);
  }

  private stopTimers(): void {
    if (this.pingTimer !== -1) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private cleanupSocket(): void {
    if (this.pingTimer !== -1) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
    const ws = this.ws;
    this.ws = null;
    this.opened = false;
    this.lastActivityAt = 0;
    if (ws !== null) {
      try {
        ws.off('open');
        ws.off('message');
        ws.off('close');
        ws.off('error');
        ws.close().catch(() => {
          // Socket is already unusable.
        });
      } catch (error) {
        // Closing an already closed socket is harmless.
      }
    }
  }

  private scheduleReconnect(): void {
    if (this.reconnectTimer !== -1) {
      return;
    }
    const delay = Math.min(30000, 1000 * Math.pow(2, this.reconnectAttempts));
    this.reconnectAttempts += 1;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (!this.manualClose) {
        this.openSocket();
      }
    }, delay);
  }

  sendFrame(type: string, payload: Object | null): boolean {
    const ws = this.ws;
    if (ws === null || !this.opened) {
      return false;
    }
    const frame: OutgoingFrame = { type: type };
    if (payload !== null) {
      frame.payload = payload;
    }
    try {
      ws.send(JSON.stringify(frame)).catch(() => {
        // Sending on a dying socket is non-fatal; reconnect will follow.
      });
      return true;
    } catch (error) {
      return false;
    }
  }

  close(): void {
    this.manualClose = true;
    this.stopTimers();
    this.cleanupSocket();
  }
}
