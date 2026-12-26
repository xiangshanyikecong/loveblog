import test from 'node:test';
import assert from 'node:assert/strict';

import { ServerAddress } from '../entry/src/main/ets/core/ServerAddress.ts';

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

test('query and fragment are stripped', () => {
  assert.equal(ServerAddress.normalize('https://demo.com/?from=qr#top'), 'https://demo.com/api/v1');
});

test('trailing slash stripped and case-insensitive v1 recognized', () => {
  assert.equal(ServerAddress.normalize('http://192.168.1.5:8000/V1/'), 'http://192.168.1.5:8000/V1');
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
