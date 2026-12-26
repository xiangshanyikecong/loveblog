import test from 'node:test';
import assert from 'node:assert/strict';

import { OutboxRetryPolicy } from '../entry/src/main/ets/core/OutboxRetryPolicy.ts';
import { OutboxStore } from '../entry/src/main/ets/core/OutboxStore.ts';

class MemoryStorage {
  constructor() {
    this.value = null;
  }

  read() {
    return this.value;
  }

  write(data) {
    this.value = data;
  }
}

const transportError = { kind: 'transport', message: 'offline' };
const validationError = { kind: 'http', status: 422, message: 'invalid' };

test('legacy or corrupt queue data starts empty', () => {
  const storage = new MemoryStorage();
  storage.value = '[{"id":"not-a-scope-envelope"}]';
  const store = new OutboxStore(storage);
  assert.equal(store.pendingCount(), 0);
});

test('claiming another scope wipes the previous owner left-overs', () => {
  const storage = new MemoryStorage();
  const store = new OutboxStore(storage);
  store.claim('https://a.example|u1');
  store.enqueue('checkin.create', '{}', 'k1');
  assert.equal(store.pendingCount(), 1);
  store.claim('https://a.example|u1');
  assert.equal(store.pendingCount(), 1);
  store.claim('https://b.example|u2');
  assert.equal(store.pendingCount(), 0);
  store.enqueue('wish.create', '{}', 'k2');
  const revived = new OutboxStore(storage);
  revived.claim('https://b.example|u2');
  assert.equal(revived.pendingCount(), 1);
});

test('drain flushes FIFO and reports flushed actions', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('scope');
  store.enqueue('a', '1', 'ka', 1);
  store.enqueue('b', '2', 'kb', 2);
  const order = [];
  const result = await store.drain(async (item) => {
    order.push(item.action);
  });
  assert.deepEqual(order, ['a', 'b']);
  assert.deepEqual(result, { flushedActions: ['a', 'b'], remainingCount: 0 });
});

test('retryable failure backs off and schedules wake-up at the expiry', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('scope');
  store.enqueue('a', '1', 'ka', 1000);
  const first = await store.drain(async () => {
    throw transportError;
  }, 2000);
  assert.deepEqual(first.flushedActions, []);
  assert.equal(store.pendingCount(), 1);
  const due = store.nextDueAt();
  assert.ok(due > 2000 + 30000);
  let replayed = 0;
  await store.drain(async () => {
    replayed += 1;
  }, 2001);
  assert.equal(replayed, 0);
  await store.drain(async () => {
    replayed += 1;
  }, due + 1);
  assert.equal(replayed, 1);
  assert.equal(store.pendingCount(), 0);
});

test('permanent failure dead-letters instead of retrying forever', async () => {
  const storage = new MemoryStorage();
  const store = new OutboxStore(storage);
  store.claim('scope');
  store.enqueue('a', '1', 'ka');
  await store.drain(async () => {
    throw validationError;
  });
  assert.equal(store.pendingCount(), 0);
  const items = JSON.parse(storage.read()).items;
  assert.equal(items[0].dead, true);
});

test('exhausted retries dead-letter instead of replaying forever', async () => {
  const storage = new MemoryStorage();
  const store = new OutboxStore(storage);
  store.claim('scope');
  store.enqueue('a', '1', 'ka', 0);
  let clock = 1;
  for (let i = 0; i < OutboxRetryPolicy.maxAttempts; i++) {
    await store.drain(async () => {
      throw transportError;
    }, clock);
    clock += 7 * 60 * 60 * 1000;
  }
  assert.equal(store.pendingCount(), 0);
  const items = JSON.parse(storage.read()).items;
  assert.equal(items[0].dead, true);
  assert.match(items[0].lastError, /exhausted after 8 attempts/);
});

test('a mutation enqueued mid-drain is flushed by the follow-up pass', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('scope');
  store.enqueue('first', '1', 'k1', 1);
  let added = false;
  const result = await store.drain(async (item) => {
    if (!added) {
      added = true;
      store.enqueue('second', '2', 'k2', 2);
    }
  });
  assert.deepEqual(result.flushedActions, ['first', 'second']);
});

test('backoff grows exponentially, is jittered and capped', () => {
  assert.equal(OutboxRetryPolicy.backoffSeconds(1, 0.5), 60);
  assert.equal(OutboxRetryPolicy.backoffSeconds(2, 0.5), 120);
  assert.ok(OutboxRetryPolicy.backoffSeconds(1, 0) >= 30);
  const capped = OutboxRetryPolicy.backoffSeconds(30, 1);
  assert.ok(capped <= 6 * 60 * 60 * 1.2 + 0.001);
  assert.ok(capped >= 6 * 60 * 60 * 0.8 - 0.001);
});

test('classifies http statuses like the iOS retry policy', () => {
  assert.equal(OutboxRetryPolicy.classify({ kind: 'http', status: 429, message: 'x' }).kind, 'retryable');
  assert.equal(OutboxRetryPolicy.classify({ kind: 'http', status: 503, message: 'x' }).kind, 'retryable');
  assert.equal(OutboxRetryPolicy.classify({ kind: 'http', status: 408, message: 'x' }).kind, 'retryable');
  assert.equal(OutboxRetryPolicy.classify({ kind: 'http', status: 400, message: 'x' }).kind, 'permanent');
  assert.equal(OutboxRetryPolicy.classify({ kind: 'decoding', message: 'x' }).kind, 'permanent');
  assert.equal(OutboxRetryPolicy.classify({ kind: 'transport', message: 'x' }).kind, 'retryable');
});
