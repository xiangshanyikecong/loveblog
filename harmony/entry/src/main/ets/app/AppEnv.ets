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

import { common } from '@kit.AbilityKit';
import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CookieJar } from './CookieJar';
import { ApiError, OutboxStore, WsEnvelope } from '../core/Format';
import type { OutboxDrainResult, OutboxItem, OutboxStorage } from '../core/Format';
import { preferences } from '@kit.ArkData';
import { ApiClient } from '../net/ApiClient';
import { ServerSettings } from './ServerSettings';
import { SessionStore } from './SessionStore';

export class AppEnv {
  private static instance: AppEnv | null = null;
  private static appContext: common.UIAbilityContext | null = null;

  readonly api: ApiClient;
  readonly session: SessionStore;
  readonly outbox: OutboxSyncer;

  private constructor(pref: preferences.Preferences) {
    this.api = new ApiClient();
    this.session = new SessionStore(this.api);
    this.outbox = new OutboxSyncer(this.api, this.session, pref);
    this.api.onSessionExpired = () => {
      this.session.markSessionExpired();
    };
  }

  static init(context: common.UIAbilityContext): void {
    AppEnv.appContext = context;
    ServerSettings.init(context);
    let pref: preferences.Preferences;
    try {
      pref = preferences.getPreferencesSync(context, { name: 'love_state' });
    } catch (error) {
      pref = preferences.getPreferencesSync(context, { name: 'love_state_fallback' });
    }
    if (AppEnv.instance === null) {
      AppEnv.instance = new AppEnv(pref);
    }
    AppEnv.instance.session.initStorage();
  }

  static getInstance(): AppEnv {
    if (AppEnv.instance === null) {
      throw new Error('AppEnv has not been initialized');
    }
    return AppEnv.instance;
  }

  static context(): common.UIAbilityContext {
    if (AppEnv.appContext === null) {
      throw new Error('Application context is unavailable');
    }
    return AppEnv.appContext;
  }

  static onForeground(): void {
    if (AppEnv.instance === null) {
      return;
    }
    if (AppEnv.instance.session.state === 'loggedIn') {
      AppEnv.instance.outbox.drainIfNeeded();
    }
  }
}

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

  async sendFrame(type: string, payload: Object | null): Promise<boolean> {
    const ws = this.ws;
    if (ws === null || !this.opened) {
      return false;
    }
    const frame: OutgoingFrame = { type: type };
    if (payload !== null) {
      frame.payload = payload;
    }
    try {
      const sent = await ws.send(JSON.stringify(frame));
      return sent !== false;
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

export const ACTION_CHECKIN_CREATE: string = 'checkin.create';
export const ACTION_WISH_CREATE: string = 'wish.create';
export const ACTION_MOOD_UPSERT: string = 'mood.upsert';
export const ACTION_MESSAGE_CREATE: string = 'message.create';
export const ACTION_MOMENT_CREATE: string = 'moment.create';
export const ACTION_CHAT_SEND: string = 'chat.send';

export type OutboxListener = (actions: string[]) => void;

class ListenerEntry {
  id: number = 0;
  listener: OutboxListener;

  constructor(id: number, listener: OutboxListener) {
    this.id = id;
    this.listener = listener;
  }
}

export class OutboxEvents {
  private static entries: ListenerEntry[] = [];
  private static nextId: number = 1;

  static subscribe(listener: OutboxListener): number {
    const id = OutboxEvents.nextId;
    OutboxEvents.nextId += 1;
    OutboxEvents.entries.push(new ListenerEntry(id, listener));
    return id;
  }

  static unsubscribe(id: number): void {
    OutboxEvents.entries = OutboxEvents.entries.filter((entry: ListenerEntry): boolean => entry.id !== id);
  }

  static publish(actions: string[]): void {
    const snapshot = OutboxEvents.entries.slice();
    for (const entry of snapshot) {
      entry.listener(actions);
    }
  }
}

class PreferencesOutboxStorage implements OutboxStorage {
  private readonly pref: preferences.Preferences;
  private static readonly KEY: string = 'love.outbox.v1';

  constructor(pref: preferences.Preferences) {
    this.pref = pref;
  }

  read(): string | null {
    try {
      const value = this.pref.getSync(PreferencesOutboxStorage.KEY, '') as string;
      return value.length > 0 ? value : null;
    } catch (error) {
      return null;
    }
  }

  async write(data: string): Promise<void> {
    this.pref.putSync(PreferencesOutboxStorage.KEY, data);
    await this.pref.flush();
  }
}

class OutboxRoute {
  method: string;
  path: string;

  constructor(method: string, path: string) {
    this.method = method;
    this.path = path;
  }
}

export class OutboxSyncer {
  private readonly api: ApiClient;
  private readonly session: SessionStore;
  private readonly store: OutboxStore;
  private draining: boolean = false;
  private retryTimer: number = -1;

  constructor(api: ApiClient, session: SessionStore, pref: preferences.Preferences) {
    this.api = api;
    this.session = session;
    this.store = new OutboxStore(new PreferencesOutboxStorage(pref));
  }

  pendingCount(): number {
    return this.store.pendingCount();
  }

  private routeFor(action: string): OutboxRoute | null {
    if (action === ACTION_CHECKIN_CREATE) return new OutboxRoute('POST', '/checkins');
    if (action === ACTION_WISH_CREATE) return new OutboxRoute('POST', '/cottage/wishes');
    if (action === ACTION_MOOD_UPSERT) return new OutboxRoute('POST', '/cottage/mood');
    if (action === ACTION_MESSAGE_CREATE) return new OutboxRoute('POST', '/messages');
    if (action === ACTION_MOMENT_CREATE) return new OutboxRoute('POST', '/timeline');
    if (action === ACTION_CHAT_SEND) return new OutboxRoute('POST', '/cottage/chat/messages');
    return null;
  }

  private currentScope(): string | null {
    const profile = this.session.profile;
    if (this.session.state !== 'loggedIn' || profile === null) {
      return null;
    }
    return `${ServerSettings.apiBase}|${profile.uid}`;
  }

  captureScope(): string | null {
    return this.currentScope();
  }

  async enqueue(action: string, payload: string, idempotencyKey: string, expectedScope?: string | null): Promise<boolean> {
    const scope = this.currentScope();
    if (scope === null) {
      return false;
    }
    if (expectedScope !== undefined && (expectedScope === null || expectedScope !== scope)) {
      return false;
    }
    this.store.claim(scope);
    try {
      await this.store.enqueue(action, payload, idempotencyKey);
    } catch (error) {
      return false;
    }
    this.drainIfNeeded();
    return true;
  }

  hasPending(action: string, payload: string): boolean {
    return this.store.hasPendingResource(action, payload);
  }

  drainIfNeeded(): void {
    const scope = this.currentScope();
    if (scope === null) {
      return;
    }
    this.store.claim(scope);
    if (this.draining || this.store.pendingCount() === 0) {
      return;
    }
    this.draining = true;
    this.drain().catch(() => {
      this.draining = false;
    });
  }

  private async drain(): Promise<void> {
    const drainScope = this.currentScope();
    if (drainScope === null) {
      this.draining = false;
      return;
    }
    const ownerValid = (): boolean => this.currentScope() === drainScope;
    try {
      const result: OutboxDrainResult = await this.store.drain(async (item: OutboxItem): Promise<void> => {
        if (!ownerValid()) {
          throw new Error('outbox owner changed');
        }
        const route = this.routeFor(item.action);
        if (route === null) {
          throw new ApiError('decoding', `未知离线操作: ${item.action}`);
        }
        await this.api.requestVoidRaw(route.method, route.path, item.payload, item.idempotencyKey);
      }, undefined, undefined, ownerValid);
      if (ownerValid()) {
        this.scheduleRetry();
        if (result.flushedActions.length > 0) {
          OutboxEvents.publish(result.flushedActions);
        }
      }
    } finally {
      this.draining = false;
      const currentScope = this.currentScope();
      if (currentScope !== null && currentScope !== drainScope && this.store.pendingCount() > 0) {
        this.drainIfNeeded();
      }
    }
  }

  private scheduleRetry(): void {
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    const due = this.store.nextDueAt();
    if (due === null) {
      return;
    }
    const delay = Math.max(0, due - Date.now());
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      this.drainIfNeeded();
    }, delay);
  }
}

export type DataListener = () => void;

class DataListenerEntry {
  id: number = 0;
  topic: string = '';
  listener: DataListener;

  constructor(id: number, topic: string, listener: DataListener) {
    this.id = id;
    this.topic = topic;
    this.listener = listener;
  }
}

export class DataEvents {
  private static entries: DataListenerEntry[] = [];
  private static nextId: number = 1;

  static on(topic: string, listener: DataListener): number {
    const id = DataEvents.nextId;
    DataEvents.nextId += 1;
    DataEvents.entries.push(new DataListenerEntry(id, topic, listener));
    return id;
  }

  static off(id: number): void {
    DataEvents.entries = DataEvents.entries.filter((entry: DataListenerEntry): boolean => entry.id !== id);
  }

  static emit(topic: string): void {
    const snapshot = DataEvents.entries.slice();
    for (const entry of snapshot) {
      if (entry.topic === topic) {
        entry.listener();
      }
    }
  }
}
