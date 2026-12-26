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

import { OutboxRetryPolicy } from './OutboxRetryPolicy';
import type { OutboxFailure, RetryableErrorLike } from './OutboxRetryPolicy';

export interface OutboxItem {
  id: string;
  action: string;
  payload: string;
  idempotencyKey: string;
  createdAt: number;
  attempts: number;
  lastError: string | null;
  nextAttemptAt: number;
  dead: boolean;
}

export interface OutboxDrainResult {
  flushedActions: string[];
  remainingCount: number;
}

export interface OutboxStorage {
  read(): string | null;
  write(data: string): void;
}

interface OutboxSnapshot {
  scope: string;
  items: OutboxItem[];
}

export type OutboxExecutor = (item: OutboxItem) => Promise<void>;
export type OutboxErrorClassifier = (error: RetryableErrorLike | null | undefined) => OutboxFailure;

class IdCounter {
  private value: number = 0;

  next(): string {
    this.value += 1;
    return `${Date.now().toString(36)}-${this.value.toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
  }
}

export class OutboxStore {
  private readonly storage: OutboxStorage;
  private readonly ids: IdCounter = new IdCounter();
  private scope: string = '';
  private items: OutboxItem[] = [];
  private draining: boolean = false;

  constructor(storage: OutboxStorage) {
    this.storage = storage;
    this.load();
  }

  private load(): void {
    const raw = this.storage.read();
    if (raw === null || raw.length === 0) {
      this.scope = '';
      this.items = [];
      return;
    }
    try {
      const snapshot = JSON.parse(raw) as OutboxSnapshot;
      if (snapshot === null || typeof snapshot.scope !== 'string' || !Array.isArray(snapshot.items)) {
        this.scope = '';
        this.items = [];
        return;
      }
      const valid: OutboxItem[] = [];
      for (const item of snapshot.items) {
        if (typeof item.id === 'string' && typeof item.action === 'string' &&
          typeof item.payload === 'string' && typeof item.idempotencyKey === 'string') {
          valid.push({
            id: item.id,
            action: item.action,
            payload: item.payload,
            idempotencyKey: item.idempotencyKey,
            createdAt: typeof item.createdAt === 'number' ? item.createdAt : 0,
            attempts: typeof item.attempts === 'number' ? item.attempts : 0,
            lastError: typeof item.lastError === 'string' ? item.lastError : null,
            nextAttemptAt: typeof item.nextAttemptAt === 'number' ? item.nextAttemptAt : 0,
            dead: item.dead === true
          });
        }
      }
      this.scope = snapshot.scope;
      this.items = valid;
    } catch (error) {
      this.scope = '';
      this.items = [];
    }
  }

  private persist(): void {
    try {
      const snapshot: OutboxSnapshot = { scope: this.scope, items: this.items };
      this.storage.write(JSON.stringify(snapshot));
    } catch (error) {
      // Keep the in-memory queue usable even when disk persistence fails.
    }
  }

  claim(scope: string): void {
    if (this.scope !== scope) {
      this.scope = scope;
      this.items = [];
      this.persist();
    }
  }

  enqueue(action: string, payload: string, idempotencyKey: string, nowMs?: number): OutboxItem {
    const item: OutboxItem = {
      id: this.ids.next(),
      action: action,
      payload: payload,
      idempotencyKey: idempotencyKey,
      createdAt: nowMs !== undefined ? nowMs : Date.now(),
      attempts: 0,
      lastError: null,
      nextAttemptAt: 0,
      dead: false
    };
    this.items.push(item);
    this.persist();
    return item;
  }

  pendingCount(): number {
    let count = 0;
    for (const item of this.items) {
      if (!item.dead) {
        count += 1;
      }
    }
    return count;
  }

  pendingItems(): OutboxItem[] {
    const live = this.items.filter((item: OutboxItem): boolean => !item.dead);
    live.sort((a: OutboxItem, b: OutboxItem): number => a.createdAt - b.createdAt);
    return live;
  }

  nextDueAt(): number | null {
    let earliest: number | null = null;
    for (const item of this.items) {
      if (item.dead) {
        continue;
      }
      if (earliest === null || item.nextAttemptAt < earliest) {
        earliest = item.nextAttemptAt;
      }
    }
    return earliest;
  }

  removeAll(): void {
    this.items = [];
    this.scope = '';
    this.persist();
  }

  private dueItems(nowMs: number): OutboxItem[] {
    const due = this.items.filter((item: OutboxItem): boolean => !item.dead && item.nextAttemptAt <= nowMs);
    due.sort((a: OutboxItem, b: OutboxItem): number => a.createdAt - b.createdAt);
    return due;
  }

  private removeById(id: string): void {
    const index = this.items.findIndex((item: OutboxItem): boolean => item.id === id);
    if (index >= 0) {
      this.items.splice(index, 1);
      this.persist();
    }
  }

  private handleFailure(item: OutboxItem, error: RetryableErrorLike | null | undefined, nowMs: number, classifier?: OutboxErrorClassifier): void {
    const failure = classifier !== undefined ? classifier(error) : OutboxRetryPolicy.classify(error);
    if (failure.kind === 'permanent') {
      this.markDead(item.id, failure.reason);
      return;
    }
    const attempts = item.attempts + 1;
    if (attempts >= OutboxRetryPolicy.maxAttempts) {
      this.markDead(item.id, `exhausted after ${attempts} attempts: ${failure.reason}`);
      return;
    }
    const index = this.items.findIndex((candidate: OutboxItem): boolean => candidate.id === item.id);
    if (index < 0) {
      return;
    }
    const updated = this.items[index];
    updated.attempts = attempts;
    updated.lastError = failure.reason;
    updated.nextAttemptAt = nowMs + OutboxRetryPolicy.backoffSeconds(attempts) * 1000;
    this.persist();
  }

  private markDead(id: string, reason: string): void {
    const index = this.items.findIndex((item: OutboxItem): boolean => item.id === id);
    if (index < 0) {
      return;
    }
    const updated = this.items[index];
    updated.dead = true;
    updated.lastError = reason;
    this.persist();
  }

  async drain(execute: OutboxExecutor, nowMs?: number, classifier?: OutboxErrorClassifier): Promise<OutboxDrainResult> {
    const now = nowMs !== undefined ? nowMs : Date.now();
    const flushed: string[] = [];
    if (this.draining) {
      return { flushedActions: flushed, remainingCount: this.pendingCount() };
    }
    this.draining = true;
    try {
      while (true) {
        const due = this.dueItems(now);
        if (due.length === 0) {
          break;
        }
        for (const item of due) {
          try {
            await execute(item);
            this.removeById(item.id);
            flushed.push(item.action);
          } catch (error) {
            this.handleFailure(item, error as RetryableErrorLike, now, classifier);
          }
        }
      }
    } finally {
      this.draining = false;
    }
    return { flushedActions: flushed, remainingCount: this.pendingCount() };
  }
}
