import test from 'node:test';
import assert from 'node:assert/strict';

import { Base64, CookieParser, Format, ServerAddress } from '../entry/src/main/ets/core/Format.ts';
import { OutboxRetryPolicy, OutboxStore } from '../entry/src/main/ets/core/OutboxStore.ts';


test('base64 round trips arbitrary bytes', () => {
  for (let length = 0; length < 40; length++) {
    const bytes = new Uint8Array(length);
    for (let i = 0; i < length; i++) bytes[i] = (i * 37 + 11) % 256;
    const encoded = Base64.encode(bytes);
    assert.deepEqual(Base64.decode(encoded), bytes);
  }
});

test('base64 matches standard vectors', () => {
  assert.equal(Base64.encode(new Uint8Array([])), '');
  assert.equal(Base64.encode(new Uint8Array([102])), 'Zg==');
  assert.equal(Base64.encode(new Uint8Array([102, 111])), 'Zm8=');
  assert.equal(Base64.encode(new Uint8Array([102, 111, 111])), 'Zm9v');
  assert.equal(Base64.hexOf(new Uint8Array([0, 15, 255])), '000fff');
});


test('parses set-cookie string and strips attributes', () => {
  const cookies = CookieParser.parseSetCookieString(
    'access_token=abc.def.ghi; Path=/; HttpOnly; SameSite=lax; Max-Age=3600'
  );
  assert.deepEqual(cookies, [{ name: 'access_token', value: 'abc.def.ghi', deleted: false }]);
});

test('merges multiple set-cookie headers and honours deletion', () => {
  const headerJson = JSON.stringify({
    'Content-Type': 'application/json',
    'set-cookie': [
      'access_token=one; Path=/; HttpOnly',
      'theme=dark; Path=/',
      'theme=; Path=/; Max-Age=0'
    ]
  });
  const parsed = CookieParser.extract(headerJson, '');
  const merged = CookieParser.merge([{ name: 'theme', value: 'light' }, { name: 'old', value: 'v' }], parsed);
  assert.deepEqual(merged, [{ name: 'old', value: 'v' }, { name: 'access_token', value: 'one' }]);
});

test('parses raw cookies payload when header is absent', () => {
  const parsed = CookieParser.extract('', 'access_token=tok; Path=/; HttpOnly');
  assert.deepEqual(parsed, [{ name: 'access_token', value: 'tok', deleted: false }]);
});

test('builds Cookie header and scopes persisted jar to account', () => {
  const header = CookieParser.toHeader([{ name: 'a', value: '1' }, { name: 'b', value: 'x=y' }]);
  assert.equal(header, 'a=1; b=x=y');
  const blob = CookieParser.serialize([{ name: 'access_token', value: 'tok' }], 'https://a.example/api/v1');
  assert.deepEqual(
    CookieParser.deserialize(blob, 'https://a.example/api/v1'),
    [{ name: 'access_token', value: 'tok' }]
  );
  assert.deepEqual(CookieParser.deserialize(blob, 'https://b.example/api/v1'), []);
  assert.deepEqual(CookieParser.deserialize('not json', 'https://a.example/api/v1'), []);
});


test('parses FastAPI, Z, fractional and naive timestamps', () => {
  assert.equal(Format.parseServerDate('2026-10-02T08:30:00+00:00'), Date.UTC(2026, 9, 2, 8, 30, 0));
  assert.equal(Format.parseServerDate('2026-10-02T08:30:00Z'), Date.UTC(2026, 9, 2, 8, 30, 0));
  assert.equal(Format.parseServerDate('2026-10-02T08:30:00.123456+00:00'), Date.UTC(2026, 9, 2, 8, 30, 0, 123));
  assert.equal(Format.parseServerDate('2026-10-02T08:30:00'), Date.UTC(2026, 9, 2, 8, 30, 0));
  assert.equal(Format.parseServerDate('2026-10-02T08:30:00.250'), Date.UTC(2026, 9, 2, 8, 30, 0, 250));
  assert.equal(Format.parseServerDate('2026-10-02'), Date.UTC(2026, 9, 2));
  assert.equal(Format.parseServerDate('garbage'), null);
});

test('formats local date and time', () => {
  const local = new Date(2026, 4, 20, 9, 30, 15).getTime();
  assert.equal(Format.formatDateTime(local), '2026-05-20 09:30');
  assert.equal(Format.formatDate(local), '2026-05-20');
  assert.equal(Format.todayString(local), '2026-05-20');
});

test('relative time labels match iOS semantics', () => {
  const base = Date.UTC(2026, 4, 20, 12, 0, 0);
  assert.equal(Format.relative(base - 20 * 1000, base), '刚刚');
  assert.equal(Format.relative(base - 5 * 60 * 1000, base), '5 分钟前');
  assert.equal(Format.relative(base - 2 * 3600 * 1000, base), '2 小时前');
  assert.equal(Format.relative(base - 3 * 86400 * 1000, base), '3 天前');
});

test('duration and month helpers', () => {
  assert.equal(Format.formatHMS(0), '00:00');
  assert.equal(Format.formatHMS(65 * 1000), '01:05');
  assert.equal(Format.formatHMS(3661 * 1000), '1:01:01');
  assert.equal(Format.formatMonthKey(2026, 3), '2026-03');
  assert.equal(Format.daysInMonth(2024, 2), 29);
  assert.equal(Format.daysInMonth(2025, 2), 28);
});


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

test('claiming another scope wipes the previous owner left-overs', async () => {
  const storage = new MemoryStorage();
  const store = new OutboxStore(storage);
  store.claim('https://a.example|u1');
  await store.enqueue('checkin.create', '{}', 'k1');
  assert.equal(store.pendingCount(), 1);
  store.claim('https://a.example|u1');
  assert.equal(store.pendingCount(), 1);
  store.claim('https://b.example|u2');
  assert.equal(store.pendingCount(), 0);
  await store.enqueue('wish.create', '{}', 'k2');
  const revived = new OutboxStore(storage);
  revived.claim('https://b.example|u2');
  assert.equal(revived.pendingCount(), 1);
});

test('drain flushes FIFO and reports flushed actions', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('scope');
  await store.enqueue('a', '1', 'ka', 1);
  await store.enqueue('b', '2', 'kb', 2);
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
  await store.enqueue('a', '1', 'ka', 1000);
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
  await store.enqueue('a', '1', 'ka');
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
  await store.enqueue('a', '1', 'ka', 0);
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
  await store.enqueue('first', '1', 'k1', 1);
  let added = false;
  const result = await store.drain(async (item) => {
    if (!added) {
      added = true;
      await store.enqueue('second', '2', 'k2', 2);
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


test('bare domain uses proxy path and default port', () => {
  assert.equal(ServerAddress.normalize('demo.com'), 'https://demo.com/api/v1');
});

test('explicit api path is preserved', () => {
  assert.equal(ServerAddress.normalize('https://demo.com/api'), 'https://demo.com/api/v1');
  assert.equal(ServerAddress.normalize('https://demo.com/api/v1'), 'https://demo.com/api/v1');
});

test('domain without path appends api v1', () => {
  assert.equal(ServerAddress.normalize('https://demo.com'), 'https://demo.com/api/v1');
});

test('domain with custom path appends v1', () => {
  assert.equal(ServerAddress.normalize('https://demo.com/love'), 'https://demo.com/love/v1');
});

test('ip literal defaults to backend port 8000', () => {
  assert.equal(ServerAddress.normalize('http://192.168.1.5'), 'http://192.168.1.5:8000/v1');
  assert.equal(ServerAddress.normalize('192.168.1.5'), 'https://192.168.1.5:8000/v1');
});

test('emulator style host keeps explicit port and skips proxy path', () => {
  assert.equal(ServerAddress.normalize('http://10.0.2.2:8000'), 'http://10.0.2.2:8000/v1');
});

test('localhost defaults to backend port 8000', () => {
  assert.equal(ServerAddress.normalize('https://localhost'), 'https://localhost:8000/v1');
});

test('explicit non-default port is kept', () => {
  assert.equal(ServerAddress.normalize('https://demo.com:8443/v1'), 'https://demo.com:8443/v1');
});

test('explicit default port is not replaced by backend port inference', () => {
  assert.equal(ServerAddress.normalize('https://192.168.1.5:443/v1'), 'https://192.168.1.5/v1');
  assert.equal(ServerAddress.normalize('http://localhost:80/v1'), 'http://localhost/v1');
  assert.equal(ServerAddress.normalize('https://demo.com:443/v1'), 'https://demo.com/v1');
});

test('query and fragment are stripped', () => {
  assert.equal(ServerAddress.normalize('https://demo.com/?from=qr#top'), 'https://demo.com/api/v1');
});

test('trailing slash stripped and only recognized trailing api/v1 normalized to lowercase', () => {
  assert.equal(ServerAddress.normalize('http://192.168.1.5:8000/V1/'), 'http://192.168.1.5:8000/v1');
  assert.equal(ServerAddress.normalize('https://demo.com/api/V1'), 'https://demo.com/api/v1');
  assert.equal(ServerAddress.normalize('https://demo.com/API/v1'), 'https://demo.com/api/v1');
  assert.equal(ServerAddress.normalize('https://demo.com/MyApp/V1'), 'https://demo.com/MyApp/v1');
  assert.equal(ServerAddress.normalize('https://demo.com/V1/MyApp/v1'), 'https://demo.com/V1/MyApp/v1');
});

test('empty input returns empty', () => {
  assert.equal(ServerAddress.normalize(''), '');
  assert.equal(ServerAddress.normalize('   '), '');
});

test('unparseable input is returned as is', () => {
  assert.equal(ServerAddress.normalize('https://de mo.com'), 'https://de mo.com');
});

test('explicit port 8000 on domain skips proxy path', () => {
  assert.equal(ServerAddress.normalize('https://demo.com:8000'), 'https://demo.com:8000/v1');
});

test('strip api version removes v1 only', () => {
  assert.equal(ServerAddress.stripApiVersion('https://demo.com/api/v1'), 'https://demo.com/api');
  assert.equal(ServerAddress.stripApiVersion('http://192.168.1.5:8000/v1'), 'http://192.168.1.5:8000');
  assert.equal(ServerAddress.stripApiVersion('https://demo.com'), 'https://demo.com');
});

test('strip media api prefix removes full api v1 prefix', () => {
  assert.equal(ServerAddress.stripMediaApiPrefix('https://demo.com/api/v1'), 'https://demo.com');
  assert.equal(ServerAddress.stripMediaApiPrefix('http://192.168.1.5:8000/v1'), 'http://192.168.1.5:8000');
});

test('address validation mirrors iOS rules', () => {
  assert.equal(ServerAddress.validateAddressInput('   ', false), '请输入服务器地址');
  assert.equal(ServerAddress.validateAddressInput('demo.com', false), '请填写完整的 https:// 服务器地址');
  assert.equal(ServerAddress.validateAddressInput('https://demo.com', false), null);
  assert.equal(ServerAddress.validateAddressInput('http://192.168.1.5:8000', true), null);
  assert.equal(ServerAddress.validateAddressInput('http://10.0.2.2:8000', true), null);
  assert.notEqual(ServerAddress.validateAddressInput('http://demo.com', true), null);
  assert.notEqual(ServerAddress.validateAddressInput('http://192.168.1.5:8000', false), null);
  const garbage = ServerAddress.validateAddressInput('https://de mo.com', false);
  assert.ok(garbage !== null && garbage.includes('格式'));
});

test('health base strips api version', () => {
  assert.equal(ServerAddress.healthBase('https://demo.com/api'), 'https://demo.com/api');
  assert.equal(ServerAddress.healthBase('192.168.1.5'), 'https://192.168.1.5:8000');
});

test('local development host classification', () => {
  assert.equal(ServerAddress.isLocalDevelopmentHost('localhost'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('127.0.0.1'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('192.168.1.5'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('10.1.2.3'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('172.16.0.1'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('172.31.255.255'), true);
  assert.equal(ServerAddress.isLocalDevelopmentHost('172.32.0.1'), false);
  assert.equal(ServerAddress.isLocalDevelopmentHost('demo.com'), false);
  assert.equal(ServerAddress.isLocalDevelopmentHost('11.0.0.1'), false);
});

test('websocket and media url derivation', () => {
  assert.equal(ServerAddress.webSocketUrl('https://demo.com/api/v1', '/cottage/chat/ws'), 'wss://demo.com/api/v1/cottage/chat/ws');
  assert.equal(ServerAddress.webSocketUrl('http://192.168.1.5:8000/v1', '/cottage/listen/ws'), 'ws://192.168.1.5:8000/v1/cottage/listen/ws');
  assert.equal(ServerAddress.mediaUrl('https://demo.com/api/v1', '/uploads/a.jpg'), 'https://demo.com/uploads/a.jpg');
  assert.equal(ServerAddress.mediaUrl('https://demo.com/api/v1', 'https://cdn.example/x.jpg'), 'https://cdn.example/x.jpg');
  assert.equal(ServerAddress.thumbnailPath('/uploads/a/b.jpg'), '/uploads/a/b_thumb.jpg');
});

class FailingStorage {
  constructor() {
    this.value = null;
  }

  read() {
    return this.value;
  }

  async write() {
    throw new Error('disk full');
  }
}

test('enqueue rejects and rolls back when persistence fails', async () => {
  const storage = new FailingStorage();
  const store = new OutboxStore(storage);
  store.claim('scope');
  await assert.rejects(() => store.enqueue('mood.upsert', '{"mood_date":"2026-12-27","mood":"happy"}', 'k1'));
  assert.equal(store.pendingCount(), 0);
  assert.equal(storage.read(), null);
});

test('later update for the same mood cannot overtake a backed-off earlier one', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('scope');
  await store.enqueue('mood.upsert', '{"mood_date":"2026-12-27","mood":"first"}', 'k1', 1000);
  await store.enqueue('mood.upsert', '{"mood_date":"2026-12-27","mood":"second"}', 'k2', 1001);
  const attempted = [];
  const first = await store.drain(async (item) => {
    attempted.push(item.payload);
    throw transportError;
  }, 2000);
  assert.equal(attempted.length, 1);
  assert.deepEqual(first.flushedActions, []);
  assert.equal(store.pendingCount(), 2);
  const due = store.nextDueAt();
  assert.ok(due > 2000 + 30000);

  const delivered = [];
  await store.drain(async (item) => {
    delivered.push(item.payload);
  }, due + 1);
  assert.deepEqual(delivered, [
    '{"mood_date":"2026-12-27","mood":"first"}',
    '{"mood_date":"2026-12-27","mood":"second"}',
  ]);
  assert.equal(store.pendingCount(), 0);
});

test('scope change invalidates an in-flight drain without touching the new owner queue', async () => {
  const store = new OutboxStore(new MemoryStorage());
  store.claim('owner-a');
  await store.enqueue('mood.upsert', '{"mood_date":"2026-12-27","mood":"a"}', 'k1', 1);
  const result = await store.drain(async () => {
    store.claim('owner-b');
    await store.enqueue('mood.upsert', '{"mood_date":"2026-12-27","mood":"b"}', 'k2', 2);
  }, 10, undefined, () => true);
  assert.deepEqual(result.flushedActions, []);
  assert.equal(store.pendingCount(), 1);
  const delivered = [];
  await store.drain(async (item) => {
    delivered.push(item.payload);
  }, 20, undefined, () => true);
  assert.deepEqual(delivered, ['{"mood_date":"2026-12-27","mood":"b"}']);
  assert.equal(store.pendingCount(), 0);
});
