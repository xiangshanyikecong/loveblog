import test from 'node:test';
import assert from 'node:assert/strict';

import { Base64 } from '../entry/src/main/ets/core/Base64.ts';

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
