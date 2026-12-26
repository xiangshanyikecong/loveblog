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

import { preferences } from '@kit.ArkData';
import { ApiClient } from '../net/ApiClient';
import { ApiError } from '../net/ApiError';
import { ServerSettings } from './ServerSettings';
import { SessionStore } from './SessionStore';
import { OutboxStore } from '../core/OutboxStore';
import type { OutboxDrainResult, OutboxItem, OutboxStorage } from '../core/OutboxStore';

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

  async enqueue(action: string, payload: string, idempotencyKey: string): Promise<boolean> {
    const scope = this.currentScope();
    if (scope === null) {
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
