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

import { Format } from './Format';

export function parseTags(raw: string): string[] {
  const parts = raw.split(/[,，]/);
  const out: string[] = [];
  for (const part of parts) {
    const trimmed = part.trim();
    if (trimmed.length > 0) {
      out.push(trimmed);
    }
  }
  return out;
}

export function optionalTrim(raw: string): string | null {
  const trimmed = raw.trim();
  return trimmed.length > 0 ? trimmed : null;
}

export function validPassword(value: string): boolean {
  if (value.length < 8) {
    return false;
  }
  let hasLetter = false;
  let hasDigit = false;
  for (let i = 0; i < value.length; i++) {
    const ch = value.charAt(i);
    if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
      hasLetter = true;
    } else if (ch >= '0' && ch <= '9') {
      hasDigit = true;
    }
  }
  return hasLetter && hasDigit;
}

export function parseYuanToCents(raw: string): number | null {
  const normalized = raw.trim().replace(/[,，]/g, '.');
  if (normalized.length === 0) {
    return null;
  }
  if (!/^\d+(\.\d{1,2})?$/.test(normalized)) {
    return null;
  }
  const value = Number(normalized);
  if (!Number.isFinite(value) || value <= 0 || value > 10000000) {
    return null;
  }
  return Math.round(value * 100);
}

export function formatYuan(cents: number): string {
  return (cents / 100).toFixed(2);
}

export function ymdToDate(ymd: string | null | undefined): Date {
  if (ymd === null || ymd === undefined) {
    return new Date();
  }
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(ymd);
  if (match === null) {
    return new Date();
  }
  return new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
}

export function dateToYmd(date: Date): string {
  return Format.formatDate(date.getTime());
}

export function isoFromDate(date: Date): string {
  return date.toISOString();
}

export function isoFromLocalDateTime(date: Date, hour: number, minute: number): string {
  const p = Format.parts(date.getTime());
  return new Date(p.year, p.month - 1, p.day, hour, minute, 0, 0).toISOString();
}

export function timeString(date: Date): string {
  const p = Format.parts(date.getTime());
  const hour = p.hour < 10 ? `0${p.hour}` : `${p.hour}`;
  const minute = p.minute < 10 ? `0${p.minute}` : `${p.minute}`;
  return `${hour}:${minute}`;
}
