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

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

export interface DateParts {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
  second: number;
}

export class Format {
  static parseServerDate(raw: string): number | null {
    const value = raw.trim();
    if (value.length === 0) {
      return null;
    }
    let candidate = value;
    if (/^\d{4}-\d{2}-\d{2}$/.test(candidate)) {
      candidate = `${candidate}T00:00:00Z`;
    } else if (candidate.includes('T')) {
      const datePart = candidate.split('T')[0];
      let timeAndZone = candidate.slice(datePart.length + 1);
      const hasTime = /^\d{2}:\d{2}/.test(timeAndZone);
      if (!hasTime) {
        return null;
      }
      timeAndZone = timeAndZone.replace(/(\.\d+)?/, '');
      const hasZone = /[zZ]$/.test(candidate) || /[+-]\d{2}:?\d{2}$/.test(candidate);
      if (!hasZone) {
        candidate = candidate + 'Z';
      }
    }
    const ms = Date.parse(candidate);
    return Number.isNaN(ms) ? null : ms;
  }

  static parts(ms: number): DateParts {
    const date = new Date(ms);
    return {
      year: date.getFullYear(),
      month: date.getMonth() + 1,
      day: date.getDate(),
      hour: date.getHours(),
      minute: date.getMinutes(),
      second: date.getSeconds()
    };
  }

  static formatDateTime(ms: number): string {
    if (!Number.isFinite(ms)) {
      return '—';
    }
    const p = Format.parts(ms);
    return `${p.year}-${pad2(p.month)}-${pad2(p.day)} ${pad2(p.hour)}:${pad2(p.minute)}`;
  }

  static formatDate(ms: number): string {
    if (!Number.isFinite(ms)) {
      return '—';
    }
    const p = Format.parts(ms);
    return `${p.year}-${pad2(p.month)}-${pad2(p.day)}`;
  }

  static formatDateOnlyUTC(date: Date): string {
    return `${date.getUTCFullYear()}-${pad2(date.getUTCMonth() + 1)}-${pad2(date.getUTCDate())}`;
  }

  static todayString(nowMs?: number): string {
    return Format.formatDate(nowMs !== undefined ? nowMs : Date.now());
  }

  static parseDateOnly(value: string): number | null {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) {
      return null;
    }
    const ms = Date.parse(`${value}T00:00:00Z`);
    return Number.isNaN(ms) ? null : ms;
  }

  static relative(ms: number, nowMs?: number): string {
    const now = nowMs !== undefined ? nowMs : Date.now();
    const seconds = Math.floor((now - ms) / 1000);
    if (seconds < 60) {
      return '刚刚';
    }
    const minutes = Math.floor(seconds / 60);
    if (minutes < 60) {
      return `${minutes} 分钟前`;
    }
    const hours = Math.floor(minutes / 60);
    if (hours < 24) {
      return `${hours} 小时前`;
    }
    const days = Math.floor(hours / 24);
    if (days < 30) {
      return `${days} 天前`;
    }
    return Format.formatDate(ms);
  }

  static formatHMS(ms: number): string {
    const totalSeconds = Math.max(0, Math.floor(ms / 1000));
    const hours = Math.floor(totalSeconds / 3600);
    const minutes = Math.floor((totalSeconds % 3600) / 60);
    const seconds = totalSeconds % 60;
    if (hours > 0) {
      return `${hours}:${pad2(minutes)}:${pad2(seconds)}`;
    }
    return `${pad2(minutes)}:${pad2(seconds)}`;
  }

  static formatMonthKey(year: number, month: number): string {
    return `${year}-${pad2(month)}`;
  }

  static currentMonthKey(nowMs?: number): string {
    const p = Format.parts(nowMs !== undefined ? nowMs : Date.now());
    return Format.formatMonthKey(p.year, p.month);
  }

  static isoFromLocalDate(date: Date, hour: number, minute: number, second: number): string {
    const p = Format.parts(date.getTime());
    const local = new Date(p.year, p.month - 1, p.day, hour, minute, second);
    return local.toISOString();
  }

  static startOfDay(ms: number): number {
    const p = Format.parts(ms);
    return new Date(p.year, p.month - 1, p.day, 0, 0, 0, 0).getTime();
  }

  static daysInMonth(year: number, month: number): number {
    return new Date(year, month, 0).getDate();
  }

  static firstWeekday(year: number, month: number): number {
    return new Date(year, month - 1, 1).getDay();
  }
}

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
