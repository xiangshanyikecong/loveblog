import test from 'node:test';
import assert from 'node:assert/strict';

import { Format } from '../entry/src/main/ets/core/Format.ts';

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
