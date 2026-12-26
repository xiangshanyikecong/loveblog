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

export type OutboxFailureKind = 'retryable' | 'permanent';

export interface OutboxFailure {
  kind: OutboxFailureKind;
  reason: string;
}

export interface RetryableErrorLike {
  kind: string;
  status?: number;
  message: string;
}

export class OutboxRetryPolicy {
  static readonly maxAttempts: number = 8;
  static readonly baseDelaySeconds: number = 60;
  static readonly maxDelaySeconds: number = 6 * 60 * 60;
  static readonly jitterRatio: number = 0.2;

  static classify(error: RetryableErrorLike | null | undefined): OutboxFailure {
    if (error === null || error === undefined) {
      return { kind: 'permanent', reason: '未知错误' };
    }
    if (error.kind === 'transport' || error.kind === 'serverNotConfigured') {
      return { kind: 'retryable', reason: error.message };
    }
    if (error.kind === 'http') {
      const status = error.status !== undefined ? error.status : 0;
      if (status === 408 || status === 429 || (status >= 500 && status <= 599)) {
        return { kind: 'retryable', reason: error.message };
      }
      if (status >= 400 && status <= 499) {
        return { kind: 'permanent', reason: error.message };
      }
      return { kind: 'retryable', reason: error.message };
    }
    if (error.kind === 'decoding') {
      return { kind: 'permanent', reason: error.message };
    }
    return { kind: 'permanent', reason: error.message.length > 0 ? error.message : '未知错误' };
  }

  static backoffSeconds(attemptsSoFar: number, randomValue?: number): number {
    const shift = Math.max(0, Math.min(16, attemptsSoFar - 1));
    const exponential = Math.min(OutboxRetryPolicy.baseDelaySeconds * Math.pow(2, shift), OutboxRetryPolicy.maxDelaySeconds);
    const r = randomValue !== undefined ? randomValue : Math.random();
    const normalized = Math.max(0, Math.min(1, r));
    const jitter = exponential * OutboxRetryPolicy.jitterRatio * (normalized * 2 - 1);
    return Math.max(exponential + jitter, OutboxRetryPolicy.baseDelaySeconds / 2);
  }
}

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
  write(data: string): Promise<void>;
}

interface OutboxSnapshot {
  scope: string;
  items: OutboxItem[];
}

interface MoodResourcePayload {
  mood_date?: string | null;
  on?: string | null;
}

export type OutboxExecutor = (item: OutboxItem) => Promise<void>;
export type OutboxErrorClassifier = (error: RetryableErrorLike | null | undefined) => OutboxFailure;
export type OutboxOwnerValidator = () => boolean;

class IdCounter {
  private value: number = 0;

  next(): string {
    this.value += 1;
    return `${Date.now().toString(36)}-${this.value.toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
  }
}

function resourceKeyForPayload(action: string, payload: string): string {
  if (action === 'mood.upsert') {
    try {
      const parsed = JSON.parse(payload) as MoodResourcePayload;
      const date = typeof parsed.mood_date === 'string' && parsed.mood_date.length > 0
        ? parsed.mood_date
        : (typeof parsed.on === 'string' ? parsed.on : '');
      return `mood.upsert:${date}`;
    } catch (error) {
      return 'mood.upsert:unknown';
    }
  }
  return '';
}

export class OutboxStore {
  private readonly storage: OutboxStorage;
  private readonly ids: IdCounter = new IdCounter();
  private scope: string = '';
  private items: OutboxItem[] = [];
  private draining: boolean = false;
  private generation: number = 0;
  private writeChain: Promise<void> = Promise.resolve();
  private pendingIds: Set<string> = new Set<string>();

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

  private queueWrite(snapshot: OutboxSnapshot): Promise<void> {
    const serialized = JSON.stringify(snapshot);
    const task = this.writeChain.catch(() => {
      // A previous failed flush must not block later persistence attempts.
    }).then(async () => {
      await this.storage.write(serialized);
    });
    this.writeChain = task.catch(() => {
      // Keep the write chain alive; callers that need confirmation await task.
    });
    return task;
  }

  private persistBestEffort(): void {
    this.queueWrite({ scope: this.scope, items: this.items.slice() }).catch(() => {
      // In-memory queue stays usable; the next successful write repairs disk state.
    });
  }

  claim(scope: string): void {
    if (this.scope !== scope) {
      this.generation += 1;
      this.scope = scope;
      this.items = [];
      this.pendingIds.clear();
      this.persistBestEffort();
    }
  }

  async enqueue(action: string, payload: string, idempotencyKey: string, nowMs?: number): Promise<OutboxItem> {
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
    const scope = this.scope;
    const generation = this.generation;
    this.items.push(item);
    this.pendingIds.add(item.id);
    try {
      await this.queueWrite({ scope: scope, items: this.items.slice() });
      if (this.scope !== scope || this.generation !== generation) {
        throw new Error('outbox scope changed before persistence completed');
      }
      return item;
    } catch (error) {
      const index = this.items.findIndex((candidate: OutboxItem): boolean => candidate.id === item.id);
      if (index >= 0) {
        this.items.splice(index, 1);
      }
      this.persistBestEffort();
      throw error as Error;
    } finally {
      this.pendingIds.delete(item.id);
    }
  }

  hasPendingResource(action: string, payload: string): boolean {
    const key = resourceKeyForPayload(action, payload);
    if (key.length === 0) {
      return false;
    }
    return this.items.some((item: OutboxItem): boolean => {
      if (item.dead) {
        return false;
      }
      const itemKey = resourceKeyForPayload(item.action, item.payload);
      return itemKey.length > 0 && itemKey === key;
    });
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

  private itemResourceKey(item: OutboxItem): string {
    const key = resourceKeyForPayload(item.action, item.payload);
    return key.length > 0 ? key : `item:${item.id}`;
  }

  private hasEarlierLiveSameResource(item: OutboxItem): boolean {
    const key = this.itemResourceKey(item);
    if (key.startsWith('item:')) {
      return false;
    }
    const itemIndex = this.items.findIndex((candidate: OutboxItem): boolean => candidate.id === item.id);
    if (itemIndex < 0) {
      return false;
    }
    for (let i = 0; i < this.items.length; i++) {
      const other = this.items[i];
      if (other.id === item.id || other.dead) {
        continue;
      }
      if (this.itemResourceKey(other) !== key) {
        continue;
      }
      if (other.createdAt < item.createdAt || (other.createdAt === item.createdAt && i < itemIndex)) {
        return true;
      }
    }
    return false;
  }

  nextDueAt(): number | null {
    let earliest: number | null = null;
    for (const item of this.items) {
      if (item.dead || this.hasEarlierLiveSameResource(item)) {
        continue;
      }
      if (earliest === null || item.nextAttemptAt < earliest) {
        earliest = item.nextAttemptAt;
      }
    }
    return earliest;
  }

  removeAll(): void {
    this.generation += 1;
    this.items = [];
    this.scope = '';
    this.pendingIds.clear();
    this.persistBestEffort();
  }

  private dueItems(nowMs: number, excluded: Set<string>): OutboxItem[] {
    const due = this.items.filter((item: OutboxItem): boolean => {
      return !item.dead && item.nextAttemptAt <= nowMs && !excluded.has(item.id) && !this.pendingIds.has(item.id);
    });
    due.sort((a: OutboxItem, b: OutboxItem): number => a.createdAt - b.createdAt);
    return due;
  }

  private removeById(id: string): void {
    const index = this.items.findIndex((item: OutboxItem): boolean => item.id === id);
    if (index >= 0) {
      this.items.splice(index, 1);
      this.persistBestEffort();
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
    this.persistBestEffort();
  }

  private markDead(id: string, reason: string): void {
    const index = this.items.findIndex((item: OutboxItem): boolean => item.id === id);
    if (index < 0) {
      return;
    }
    const updated = this.items[index];
    updated.dead = true;
    updated.lastError = reason;
    this.persistBestEffort();
  }

  async drain(
    execute: OutboxExecutor,
    nowMs?: number,
    classifier?: OutboxErrorClassifier,
    isOwnerValid?: OutboxOwnerValidator
  ): Promise<OutboxDrainResult> {
    const now = nowMs !== undefined ? nowMs : Date.now();
    const flushed: string[] = [];
    if (this.draining) {
      return { flushedActions: flushed, remainingCount: this.pendingCount() };
    }
    const generation = this.generation;
    const ownerValid = (): boolean => {
      return this.generation === generation && (isOwnerValid === undefined || isOwnerValid());
    };
    const skipped: Set<string> = new Set<string>();
    this.draining = true;
    try {
      while (ownerValid()) {
        const due = this.dueItems(now, skipped);
        if (due.length === 0) {
          break;
        }
        let progressed = false;
        for (const item of due) {
          if (!ownerValid()) {
            return { flushedActions: flushed, remainingCount: this.pendingCount() };
          }
          const stillPresent = this.items.some((candidate: OutboxItem): boolean => candidate.id === item.id);
          if (!stillPresent) {
            continue;
          }
          if (this.hasEarlierLiveSameResource(item)) {
            skipped.add(item.id);
            continue;
          }
          try {
            await execute(item);
            if (!ownerValid()) {
              return { flushedActions: flushed, remainingCount: this.pendingCount() };
            }
            this.removeById(item.id);
            flushed.push(item.action);
            progressed = true;
          } catch (error) {
            if (!ownerValid()) {
              return { flushedActions: flushed, remainingCount: this.pendingCount() };
            }
            this.handleFailure(item, error as RetryableErrorLike, now, classifier);
            progressed = true;
          }
        }
        if (!progressed) {
          break;
        }
      }
    } finally {
      await this.writeChain.catch(() => {
        // Best-effort state transitions were already applied in memory.
      });
      this.draining = false;
    }
    return { flushedActions: flushed, remainingCount: this.pendingCount() };
  }
}
