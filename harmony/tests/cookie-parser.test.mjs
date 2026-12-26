import test from 'node:test';
import assert from 'node:assert/strict';

import { CookieParser } from '../entry/src/main/ets/core/CookieParser.ts';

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
