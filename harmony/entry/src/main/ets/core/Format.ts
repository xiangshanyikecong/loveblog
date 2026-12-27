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


const ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

export class Base64 {
  static encode(bytes: Uint8Array): string {
    let out = '';
    let i = 0;
    while (i + 2 < bytes.length) {
      const n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63] +
        ALPHABET[(n >> 6) & 63] + ALPHABET[n & 63];
      i += 3;
    }
    const remaining = bytes.length - i;
    if (remaining === 1) {
      const n = bytes[i] << 16;
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63] + '==';
    } else if (remaining === 2) {
      const n = (bytes[i] << 16) | (bytes[i + 1] << 8);
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63] +
        ALPHABET[(n >> 6) & 63] + '=';
    }
    return out;
  }

  static decode(input: string): Uint8Array {
    let cleaned = '';
    for (let i = 0; i < input.length; i++) {
      let ch = input.charAt(i);
      if (ch === '-') {
        ch = '+';
      } else if (ch === '_') {
        ch = '/';
      }
      if (ch !== ' ' && ch !== '\n' && ch !== '\r' && ch !== '\t') {
        cleaned += ch;
      }
    }
    while (cleaned.endsWith('=')) {
      cleaned = cleaned.slice(0, -1);
    }
    if (cleaned.length % 4 === 1) {
      return new Uint8Array(0);
    }
    const lookup = new Map<string, number>();
    for (let i = 0; i < ALPHABET.length; i++) {
      lookup.set(ALPHABET.charAt(i), i);
    }
    const out: number[] = [];
    let buffer = 0;
    let bits = 0;
    for (let i = 0; i < cleaned.length; i++) {
      const value = lookup.get(cleaned.charAt(i));
      if (value === undefined) {
        continue;
      }
      buffer = (buffer << 6) | value;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((buffer >> bits) & 0xFF);
      }
    }
    return new Uint8Array(out);
  }

  static hexOf(bytes: Uint8Array): string {
    let out = '';
    for (let i = 0; i < bytes.length; i++) {
      const part = bytes[i].toString(16);
      out += part.length === 1 ? '0' + part : part;
    }
    return out;
  }
}


export interface ParsedCookie {
  name: string;
  value: string;
  deleted: boolean;
}

export interface StoredCookie {
  name: string;
  value: string;
}

const ATTRIBUTE_NAMES: string[] = [
  'path',
  'domain',
  'expires',
  'max-age',
  'samesite',
  'secure',
  'httponly',
  'priority',
  'partitioned',
  'version',
  'comment'
];

interface HeaderCookies {
  'set-cookie'?: string | string[];
  'Set-Cookie'?: string | string[];
}

function isAttribute(name: string): boolean {
  return ATTRIBUTE_NAMES.includes(name.toLowerCase());
}

export class CookieParser {
  static parseSetCookieString(input: string): ParsedCookie[] {
    const out: ParsedCookie[] = [];
    if (input.length === 0) {
      return out;
    }
    const lines = input.split(/\r?\n/);
    for (const rawLine of lines) {
      let line = rawLine.trim();
      if (line.length === 0) {
        continue;
      }
      if (line.toLowerCase().startsWith('set-cookie:')) {
        line = line.slice('set-cookie:'.length).trim();
      }
      const deleted = /max-age\s*=\s*0(?:\D|$)/i.test(line) ||
        /expires\s*=\s*thu,\s*01\s*jan\s*1970/i.test(line);
      const segments = line.split(';');
      for (const rawSegment of segments) {
        const segment = rawSegment.trim();
        const eq = segment.indexOf('=');
        if (eq <= 0) {
          continue;
        }
        const name = segment.slice(0, eq).trim();
        const value = segment.slice(eq + 1).trim();
        if (name.length === 0 || isAttribute(name)) {
          continue;
        }
        out.push({ name: name, value: value, deleted: deleted || value.length === 0 });
      }
    }
    return out;
  }

  static parseHeaderJson(headerJson: string): ParsedCookie[] {
    const out: ParsedCookie[] = [];
    if (headerJson.length === 0) {
      return out;
    }
    let parsed: HeaderCookies;
    try {
      parsed = JSON.parse(headerJson) as HeaderCookies;
    } catch (error) {
      return out;
    }
    let raw: string | string[] | undefined = parsed['set-cookie'];
    if (raw === undefined) {
      raw = parsed['Set-Cookie'];
    }
    if (raw === undefined) {
      return out;
    }
    if (typeof raw === 'string') {
      return CookieParser.parseSetCookieString(raw);
    }
    for (const entry of raw) {
      const parsedEntries = CookieParser.parseSetCookieString(entry);
      for (const entryParsed of parsedEntries) {
        out.push(entryParsed);
      }
    }
    return out;
  }

  static extract(headerJson: string, rawCookies: string): ParsedCookie[] {
    const fromHeader = CookieParser.parseHeaderJson(headerJson);
    if (fromHeader.length > 0) {
      return fromHeader;
    }
    return CookieParser.parseSetCookieString(rawCookies);
  }

  static merge(existing: StoredCookie[], updates: ParsedCookie[]): StoredCookie[] {
    const working: StoredCookie[] = [];
    for (const cookie of existing) {
      working.push({ name: cookie.name, value: cookie.value });
    }
    for (const update of updates) {
      const index = working.findIndex((item: StoredCookie): boolean => item.name === update.name);
      if (update.deleted) {
        if (index >= 0) {
          working.splice(index, 1);
        }
        continue;
      }
      if (index >= 0) {
        working[index] = { name: update.name, value: update.value };
      } else {
        working.push({ name: update.name, value: update.value });
      }
    }
    return working;
  }

  static toHeader(cookies: StoredCookie[]): string {
    const parts: string[] = [];
    for (const cookie of cookies) {
      if (cookie.name.length > 0 && cookie.value.length > 0) {
        parts.push(`${cookie.name}=${cookie.value}`);
      }
    }
    return parts.join('; ');
  }

  static serialize(cookies: StoredCookie[], account: string): string {
    return JSON.stringify({ account: account, cookies: cookies });
  }

  static deserialize(blob: string, expectedAccount: string): StoredCookie[] {
    if (blob.length === 0) {
      return [];
    }
    try {
      const payload = JSON.parse(blob) as CookieStoragePayload;
      if (payload.account !== expectedAccount || !Array.isArray(payload.cookies)) {
        return [];
      }
      const out: StoredCookie[] = [];
      for (const item of payload.cookies) {
        if (typeof item.name === 'string' && typeof item.value === 'string') {
          out.push({ name: item.name, value: item.value });
        }
      }
      return out;
    } catch (error) {
      return [];
    }
  }
}

interface CookieStoragePayload {
  account: string;
  cookies: StoredCookie[];
}


export const DEFAULT_BACKEND_PORT = 8000;

interface ParsedUrl {
  scheme: string;
  host: string;
  port: number | null;
  path: string;
}

function trimTrailingSlashes(value: string): string {
  let out = value;
  while (out.endsWith('/')) {
    out = out.slice(0, -1);
  }
  return out;
}

function schemeDefaultPort(scheme: string): number {
  return scheme === 'https' ? 443 : 80;
}

function parseUrl(raw: string): ParsedUrl | null {
  const match = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/([^/?#]*)([^?#]*)/.exec(raw);
  if (match === null) {
    return null;
  }
  const scheme = match[1].toLowerCase();
  const authority = match[2];
  const rawPath = match[3].length > 0 ? match[3] : '/';
  if (authority.length === 0) {
    return null;
  }
  let hostPort = authority;
  const at = hostPort.lastIndexOf('@');
  if (at >= 0) {
    hostPort = hostPort.slice(at + 1);
  }
  if (hostPort.length === 0 || /\s/.test(hostPort)) {
    return null;
  }
  let host = '';
  let portText = '';
  if (hostPort.startsWith('[')) {
    const end = hostPort.indexOf(']');
    if (end < 0) {
      return null;
    }
    host = hostPort.slice(0, end + 1);
    const rest = hostPort.slice(end + 1);
    if (rest.startsWith(':')) {
      portText = rest.slice(1);
    } else if (rest.length > 0) {
      return null;
    }
  } else {
    const colon = hostPort.lastIndexOf(':');
    if (colon >= 0) {
      host = hostPort.slice(0, colon);
      portText = hostPort.slice(colon + 1);
    } else {
      host = hostPort;
    }
  }
  if (host.length === 0) {
    return null;
  }
  if (portText.length > 0 && !/^\d+$/.test(portText)) {
    return null;
  }
  let port: number | null = null;
  if (portText.length > 0) {
    const parsedPort = Number(portText);
    if (!Number.isInteger(parsedPort) || parsedPort < 0 || parsedPort > 65535) {
      return null;
    }
    port = parsedPort;
  }
  return { scheme: scheme, host: host.toLowerCase(), port: port, path: rawPath };
}

function pathSegments(path: string): string[] {
  const parts = path.split('/');
  const out: string[] = [];
  for (const part of parts) {
    if (part.length > 0) {
      out.push(part);
    }
  }
  return out;
}

function isIPv4(host: string): boolean {
  const parts = host.split('.');
  if (parts.length !== 4) {
    return false;
  }
  for (const part of parts) {
    if (part.length === 0 || part.length > 3) {
      return false;
    }
    for (let i = 0; i < part.length; i++) {
      const code = part.charCodeAt(i);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    const value = Number(part);
    if (!Number.isInteger(value) || value < 0 || value > 255) {
      return false;
    }
  }
  return true;
}

function isIPLiteral(rawHost: string): boolean {
  const host = rawHost.toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    return true;
  }
  return isIPv4(host);
}

function shouldUseProxyPath(hostRaw: string, port: number | null): boolean {
  const host = hostRaw.toLowerCase();
  if (port === DEFAULT_BACKEND_PORT) {
    return false;
  }
  if (host === '10.0.2.2' || host === 'localhost') {
    return false;
  }
  if (isIPLiteral(host)) {
    return false;
  }
  if (!host.includes('.')) {
    return false;
  }
  return true;
}

function shouldUseBackendPort(hostRaw: string, segments: string[]): boolean {
  const host = hostRaw.toLowerCase();
  if (segments.length > 0 && segments[0].toLowerCase() === 'api') {
    return false;
  }
  if (host === '10.0.2.2' || host === 'localhost') {
    return true;
  }
  if (isIPLiteral(host)) {
    return true;
  }
  return !host.includes('.');
}

function normalizeApiPath(host: string, port: number | null, segments: string[]): string[] {
  if (segments.length === 0) {
    return shouldUseProxyPath(host, port) ? ['api', 'v1'] : ['v1'];
  }
  if (segments.length === 1 && segments[0].toLowerCase() === 'api') {
    return ['api', 'v1'];
  }
  const out = segments.slice();
  if (out[out.length - 1].toLowerCase() === 'v1') {
    out[out.length - 1] = 'v1';
    if (out.length >= 2 && out[out.length - 2].toLowerCase() === 'api') {
      out[out.length - 2] = 'api';
    }
    return out;
  }
  out.push('v1');
  return out;
}

export class ServerAddress {
  static normalize(raw: string): string {
    let value = trimTrailingSlashes(raw.trim());
    if (value.length === 0) {
      return '';
    }
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'https://' + value;
    }
    const parsed = parseUrl(value);
    if (parsed === null) {
      return value;
    }
    const originalPort = parsed.port;
    const explicitPort = originalPort !== null;
    const originalSegments = pathSegments(parsed.path);
    const normalizedSegments = normalizeApiPath(parsed.host, originalPort, originalSegments);
    const backendPort = shouldUseBackendPort(parsed.host, normalizedSegments);
    let port: number | null = null;
    if (explicitPort) {
      port = originalPort;
    } else if (backendPort) {
      port = DEFAULT_BACKEND_PORT;
    }
    const portPart = port !== null && port !== schemeDefaultPort(parsed.scheme) ? `:${port}` : '';
    const path = normalizedSegments.length === 0 ? '/' : '/' + normalizedSegments.join('/');
    const normalized = `${parsed.scheme}://${parsed.host}${portPart}${path}`;
    return normalized.endsWith('/') ? normalized.slice(0, -1) : normalized;
  }

  static stripApiVersion(value: string): string {
    const trimmed = value.trim();
    if (trimmed.toLowerCase().endsWith('/v1')) {
      return trimTrailingSlashes(trimmed.slice(0, -3));
    }
    return trimTrailingSlashes(trimmed);
  }

  static stripMediaApiPrefix(value: string): string {
    const trimmed = value.trim();
    const lowered = trimmed.toLowerCase();
    if (lowered.endsWith('/api/v1')) {
      return trimTrailingSlashes(trimmed.slice(0, -7));
    }
    if (lowered.endsWith('/v1')) {
      return trimTrailingSlashes(trimmed.slice(0, -3));
    }
    return trimTrailingSlashes(trimmed);
  }

  static isLocalDevelopmentHost(rawHost: string): boolean {
    let host = rawHost.toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.slice(1, -1);
    }
    if (host === 'localhost' || host === '10.0.2.2' || host === '::1') {
      return true;
    }
    if (!isIPv4(host)) {
      return false;
    }
    const octets = host.split('.').map((part: string): number => Number(part));
    return octets[0] === 10 ||
      (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31) ||
      (octets[0] === 192 && octets[1] === 168) ||
      octets[0] === 127;
  }

  static validateAddressInput(raw: string, allowCleartext: boolean): string | null {
    const trimmed = raw.trim();
    if (trimmed.length === 0) {
      return '请输入服务器地址';
    }
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return '请填写完整的 https:// 服务器地址';
    }
    const parsed = parseUrl(trimmed);
    if (parsed === null) {
      return '服务器地址格式不正确';
    }
    const isHttps = parsed.scheme === 'https';
    if (!isHttps && (!allowCleartext || !ServerAddress.isLocalDevelopmentHost(parsed.host))) {
      return '为保护账号和会话，正式版仅允许 HTTPS；本地 HTTP 仅限调试版私有地址';
    }
    return null;
  }

  static origin(value: string): string {
    const parsed = parseUrl(value.trim());
    if (parsed === null) {
      return '';
    }
    const port = parsed.port !== null ? parsed.port : schemeDefaultPort(parsed.scheme);
    return `${parsed.scheme}://${parsed.host}:${port}`;
  }

  static healthBase(raw: string): string {
    return ServerAddress.stripApiVersion(ServerAddress.normalize(raw));
  }

  static webSocketUrl(apiBase: string, path: string): string {
    if (apiBase.length === 0) {
      return '';
    }
    const parsed = parseUrl(apiBase);
    if (parsed === null) {
      return '';
    }
    const scheme = parsed.scheme === 'https' ? 'wss' : 'ws';
    const suffix = path.startsWith('/') ? path : '/' + path;
    const basePath = parsed.path.endsWith('/') ? parsed.path.slice(0, -1) : parsed.path;
    const portPart = parsed.port !== null && parsed.port !== schemeDefaultPort(parsed.scheme) ? `:${parsed.port}` : '';
    return `${scheme}://${parsed.host}${portPart}${basePath}${suffix}`;
  }

  static mediaUrl(apiBase: string, path: string | null | undefined): string {
    if (path === null || path === undefined || path.length === 0) {
      return '';
    }
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return path;
    }
    const base = ServerAddress.stripMediaApiPrefix(apiBase);
    const suffix = path.startsWith('/') ? path : '/' + path;
    return base + suffix;
  }

  static thumbnailPath(path: string): string {
    if (!path.startsWith('/')) {
      return path;
    }
    const dot = path.lastIndexOf('.');
    if (dot <= 0) {
      return path + '_thumb.jpg';
    }
    return path.slice(0, dot) + '_thumb.jpg';
  }
}

export class ApiError extends Error {
  kind: string;
  status: number;
  detail: string;
  isSessionExpired: boolean;
  isTransport: boolean;

  constructor(kind: string, message: string, status: number = 0, detail: string = '') {
    super(message);
    this.name = 'ApiError';
    this.kind = kind;
    this.status = status;
    this.detail = detail;
    this.isSessionExpired = kind === 'http' && status === 401;
    this.isTransport = kind === 'transport';
  }

  static serverNotConfigured(): ApiError {
    return new ApiError('serverNotConfigured', '请先填写服务器地址');
  }

  static transport(kind: string, rawMessage: string = ''): ApiError {
    if (kind === 'offline') {
      return new ApiError('transport', '网络未连接，请检查网络后重试', 0, kind);
    }
    if (kind === 'timedOut') {
      return new ApiError('transport', '连接超时，请检查服务器地址与网络', 0, kind);
    }
    if (kind === 'cannotReachHost') {
      return new ApiError('transport', '无法连接到服务器，请检查地址是否正确（直连后端需带端口 :8000）', 0, kind);
    }
    if (kind === 'insecureConnection') {
      return new ApiError('transport', '安全连接失败，请确认服务器证书有效', 0, kind);
    }
    const suffix = rawMessage.length > 0 ? `：${rawMessage}` : '';
    return new ApiError('transport', `网络错误${suffix}`, 0, kind);
  }

  static http(status: number, detail: string): ApiError {
    let message = detail;
    if (message.length === 0) {
      if (status === 401) {
        message = '未授权，请检查用户名与密码';
      } else if (status === 403) {
        message = '访问被拒绝';
      } else if (status === 404) {
        message = '服务器可达，但未找到接口（请确认地址含端口 :8000）';
      } else if (status === 413) {
        message = '内容过大，请压缩后重试';
      } else if (status === 429) {
        message = '操作过于频繁，请稍后再试';
      } else {
        message = `服务器返回错误 (${status})`;
      }
    }
    return new ApiError('http', message, status, detail);
  }

  static decoding(detail: string): ApiError {
    return new ApiError('decoding', '服务器响应格式异常，请确认客户端与服务端版本匹配', 0, detail);
  }

  static describe(error: Error | Object | null | undefined): string {
    if (error instanceof ApiError) {
      return error.message;
    }
    if (error instanceof Error && error.message.length > 0) {
      return error.message;
    }
    return '操作失败，请稍后重试';
  }

  static extractDetail(bodyText: string): string {
    if (bodyText.length === 0) {
      return '';
    }
    try {
      const envelope = JSON.parse(bodyText) as DetailEnvelope;
      if (envelope === null || envelope.detail === undefined || envelope.detail === null) {
        return '';
      }
      if (typeof envelope.detail === 'string') {
        return envelope.detail;
      }
      const items = envelope.detail as ValidationItem[];
      const parts: string[] = [];
      for (const item of items) {
        if (item.msg !== undefined && item.msg.length > 0) {
          const loc = item.loc ?? [];
          const pathParts: string[] = [];
          for (const entry of loc) {
            pathParts.push(String(entry));
          }
          parts.push(pathParts.length > 0 ? `${pathParts.join('.')}: ${item.msg}` : item.msg);
        }
      }
      return parts.join('；');
    } catch (error) {
      return '';
    }
  }

  static fromNetwork(error: BusinessErrorLike | null | undefined): ApiError {
    if (error === null || error === undefined) {
      return ApiError.transport('other', '');
    }
    const code = error.code ?? 0;
    const message = error.message ?? '';
    if (code === 2300028) {
      return ApiError.transport('timedOut', message);
    }
    if (code === 2300006 || code === 2300007) {
      return ApiError.transport('cannotReachHost', message);
    }
    if (code === 2300060 || code === 2300077 || code === 2300087) {
      return ApiError.transport('insecureConnection', message);
    }
    const lowered = message.toLowerCase();
    if (lowered.includes('timeout') || lowered.includes('timed out')) {
      return ApiError.transport('timedOut', message);
    }
    if (lowered.includes('resolve') || lowered.includes('connect') || lowered.includes('refused')) {
      return ApiError.transport('cannotReachHost', message);
    }
    if (lowered.includes('certificate') || lowered.includes('ssl') || lowered.includes('tls')) {
      return ApiError.transport('insecureConnection', message);
    }
    if (lowered.includes('offline') || lowered.includes('network is unreachable') || lowered.includes('no route')) {
      return ApiError.transport('offline', message);
    }
    return ApiError.transport('other', message);
  }
}

export interface BusinessErrorLike {
  code?: number;
  message?: string;
}

interface DetailEnvelope {
  detail?: string | ValidationItem[] | null;
}

interface ValidationItem {
  msg?: string;
  loc?: Array<string | number>;
}

export interface Page<T> {
  items: T[];
  total: number;
}

export interface ReadAllResult {
  updated: number;
}

// Auth

export interface LoginRequest {
  username: string;
  password: string;
  totp_code?: string;
}

export interface TokenResponse {
  access_token?: string;
  token_type?: string;
  expires_in?: number;
  role?: string;
}

export interface UserProfile {
  uid: string;
  username: string;
  nickname: string;
  avatar?: string | null;
  role: string;
}

export interface BootstrapStatus {
  bootstrapped: boolean;
}

export interface BootstrapRegisterRequest {
  username: string;
  password: string;
  nickname: string;
  role: string;
  site_name?: string;
  love_start_date?: string;
}

export interface RegisterRequest {
  username: string;
  password: string;
  nickname: string;
  role: string;
}

export interface PasswordRecoveryRequest {
  username: string;
  new_password: string;
}

export interface PartnerUpdateRequest {
  nickname?: string;
}

export interface HealthResponse {
  app?: string;
  database?: string;
  redis?: string;
}

// Dashboard

export interface LoveClock {
  days: number;
  hours: number;
  minutes: number;
  seconds: number;
}

export interface DashboardStats {
  article_count: number;
  album_count: number;
  event_count: number;
  message_count: number;
}

export interface CoupleMember {
  role?: string | null;
  nickname?: string | null;
  avatar?: string | null;
}

export interface CoupleInfo {
  partner_a?: CoupleMember | null;
  partner_b?: CoupleMember | null;
}

export interface Dashboard {
  love_clock: LoveClock;
  love_clock_active?: boolean;
  stats: DashboardStats;
  couple: CoupleInfo;
  recent_events: Event[];
  latest_articles: ArticleSummary[];
  latest_albums: AlbumSummary[];
  latest_messages: Message[];
}

export interface OnThisDayArticle {
  aid: string;
  title: string;
  excerpt?: string | null;
  created_at: string;
}

export interface OnThisDayAlbum {
  alb_id: string;
  title: string;
  cover_url?: string | null;
  created_at: string;
}

export interface OnThisDaySong {
  song_id: string;
  name: string;
  artists: string[];
  cover_url?: string | null;
  played_at: string;
}

export interface OnThisDayTotals {
  articles: number;
  albums: number;
  songs: number;
}

export interface OnThisDayYear {
  year: number;
  articles: OnThisDayArticle[];
  albums: OnThisDayAlbum[];
  songs: OnThisDaySong[];
  totals: OnThisDayTotals;
}

export interface OnThisDay {
  date: string;
  years: OnThisDayYear[];
  totals: OnThisDayTotals;
}

// Events

export interface Event {
  eid: string;
  title: string;
  date: string;
  type: string;
  creator_uid: string;
  creator_nickname: string;
  is_important: boolean;
  is_yearly_repeat: boolean;
  visibility: string;
  tags: string[];
  next_occurrence_days?: number | null;
  created_at: string;
}

export interface EventUpsert {
  title: string;
  date: string;
  type: string;
  is_important: boolean;
  is_yearly_repeat: boolean;
  visibility: string;
  tags: string[];
}

// Comments

export interface CommentNode {
  cid: string;
  parent_cid?: string | null;
  content: string;
  author_uid: string;
  author_nickname: string;
  mention_uids: string[];
  created_at: string;
  replies: CommentNode[];
}

export interface CommentCreate {
  content: string;
  parent_cid?: string;
}

// Articles

export interface ArticleSummary {
  aid: string;
  title: string;
  excerpt?: string | null;
  cover_url?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  version: number;
  author_uid: string;
  author_nickname: string;
  published_at?: string | null;
  created_at: string;
  collaborator_uids: string[];
}

export interface ArticleBlock {
  bid: string;
  block_type: string;
  content: string;
  sort_order: number;
  author_uid: string;
  author_nickname: string;
}

export interface ArticleDetail {
  aid: string;
  title: string;
  excerpt?: string | null;
  cover_url?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  version: number;
  author_uid: string;
  author_nickname: string;
  published_at?: string | null;
  created_at: string;
  collaborator_uids: string[];
  blocks: ArticleBlock[];
  comments: CommentNode[];
}

export interface ArticleBlockInput {
  bid?: string | null;
  block_type: string;
  content: string;
  sort_order: number;
}

export interface ArticleUpsert {
  title: string;
  excerpt?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  cover_url?: string | null;
  tags: string[];
  blocks: ArticleBlockInput[];
}

export interface ContentVersion {
  vid: string;
  content_type: string;
  content_id: string;
  version: number;
  title?: string | null;
  snapshot?: Object | null;
  note?: string | null;
  actor_uid?: string | null;
  actor_nickname?: string | null;
  created_at: string;
}

export interface ContentVersionList {
  items: ContentVersion[];
  total: number;
}

// Albums

export interface AlbumSummary {
  alb_id: string;
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  author_uid: string;
  author_nickname: string;
  media_count: number;
  created_at: string;
}

export interface AlbumMedia {
  media_id: string;
  media_type: string;
  file_url: string;
  thumbnail_url?: string | null;
  file_size?: number | null;
  mime_type?: string | null;
  is_encrypted: boolean;
}

export interface AlbumDetail {
  alb_id: string;
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  author_uid: string;
  author_nickname: string;
  media_count: number;
  created_at: string;
  media_items: AlbumMedia[];
  comments: CommentNode[];
}

export interface AlbumMediaInput {
  media_type: string;
  file_url: string;
  thumbnail_url?: string | null;
  file_size?: number | null;
  mime_type?: string | null;
  is_encrypted: boolean;
}

export interface AlbumUpsert {
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  tags: string[];
  media_items: AlbumMediaInput[];
}

// Messages

export interface Message {
  msg_id: string;
  content: string;
  is_public: boolean;
  tags: string[];
  is_deleted: boolean;
  version: number;
  created_at: string;
  updated_at: string;
  author_uid?: string | null;
  author_nickname?: string | null;
  visitor_name?: string | null;
}

export interface MessageCreate {
  content: string;
  is_public: boolean;
  tags: string[];
}

export interface MessagePatch {
  content?: string;
  is_public?: boolean;
}

// Timeline

export interface Moment {
  mid: string;
  author_uid: string;
  author_nickname: string;
  content: string;
  media_urls: string[];
  audio_url?: string | null;
  audio_duration_sec?: number | null;
  location?: string | null;
  visibility: string;
  tags: string[];
  timestamp: string;
  comments: CommentNode[];
}

export interface TimelineList {
  items: Moment[];
  page: number;
  page_size: number;
  total: number;
  has_next: boolean;
  sort: string;
}

export interface MomentCreate {
  content: string;
  media_urls: string[];
  visibility: string;
}

// Search

export interface SearchResultItem {
  type: string;
  id: string;
  title: string;
  snippet: string;
  url: string;
  date: string;
  tags: string[];
  visibility: string;
  is_encrypted: boolean;
  author_nickname?: string | null;
}

export interface SearchResponse {
  items: SearchResultItem[];
  total: number;
  page: number;
  page_size: number;
}

// Notifications

export interface AppNotification {
  nid: string;
  type: string;
  title: string;
  body?: string | null;
  link?: string | null;
  source_type?: string | null;
  source_id?: string | null;
  is_read: boolean;
  created_at: string;
  read_at?: string | null;
}

export interface NotificationList {
  items: AppNotification[];
  total: number;
  unread_count: number;
}

// Upload / capsules

export interface UploadResult {
  url: string;
  thumbnail_url?: string | null;
  file_name: string;
  content_type: string;
  size: number;
}

export interface Capsule {
  uuid: string;
  content?: string | null;
  open_at: string;
  created_at: string;
  author_uid: string;
  author_nickname: string;
  is_open: boolean;
  has_media: boolean;
  media_type?: string | null;
  media_duration_sec?: number | null;
  media_url?: string | null;
}

export interface CapsuleCreate {
  content: string;
  open_at: string;
}

// Cottage chat / keys

export interface ChatKeyMeta {
  initialized: boolean;
  salt?: string | null;
  kdf?: string | null;
  kdf_hash?: string | null;
  iterations?: number | null;
  algo?: string | null;
  verifier_iv?: string | null;
  verifier_cipher?: string | null;
  needs_re_encrypt?: boolean | null;
}

export interface ChatKeySetup {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
  verifier_hash: string;
}

export interface ChatKeyVerify {
  proof_iv: string;
  proof_cipher: string;
}

export interface ReplyPreview {
  mid: string;
  sender_nickname: string;
  type: string;
  content?: string | null;
  is_recalled: boolean;
}

export interface ChatMessage {
  id: number;
  mid: string;
  sender_uid: string;
  sender_nickname: string;
  is_self: boolean;
  type: string;
  content?: string | null;
  media_url?: string | null;
  audio_duration_sec?: number | null;
  is_favorite: boolean;
  is_future: boolean;
  is_recalled: boolean;
  can_recall: boolean;
  recalled_at?: string | null;
  reply_to?: ReplyPreview | null;
  read_at?: string | null;
  visible_at?: string | null;
  created_at: string;
  is_encrypted: boolean;
  iv?: string | null;
  ciphertext?: string | null;
  algo?: string | null;
}

export interface ChatHistory {
  items: ChatMessage[];
  has_more: boolean;
  first_unread_mid?: string | null;
  next_before_id?: number | null;
}

export interface ChatSend {
  type: string;
  content?: string | null;
  media_url?: string | null;
  audio_duration_sec?: number | null;
  visible_at?: string | null;
  reply_to_mid?: string | null;
  is_encrypted: boolean;
  iv?: string | null;
  ciphertext?: string | null;
  algo?: string | null;
}

export interface ChatState {
  partner_uid: string;
  partner_nickname: string;
  partner_online: boolean;
  partner_online_since?: string | null;
  partner_last_active_at?: string | null;
  self_online: boolean;
  unread: number;
}

export interface PinnedQuote {
  mid: string;
  content: string;
  sender_nickname: string;
  created_at: string;
}

// Mood / check-in / wishes / questions

export interface Mood {
  mid: string;
  author_uid: string;
  author_nickname: string;
  is_self: boolean;
  mood_date: string;
  mood: string;
  emoji?: string | null;
  note?: string | null;
  created_at: string;
  updated_at: string;
}

export interface MoodCreate {
  mood: string;
  emoji?: string | null;
  note?: string | null;
  mood_date?: string | null;
}

export interface TodayMoods {
  mine?: Mood | null;
  partner?: Mood | null;
}

export interface MoodCalendar {
  year: number;
  month: number;
  items: Mood[];
}

export interface CheckIn {
  cid: string;
  author_uid: string;
  author_nickname: string;
  content?: string | null;
  media_urls: string[];
  location_text?: string | null;
  location_status: string;
  location_provider?: string | null;
  created_at: string;
}

export interface CheckInCreate {
  content?: string | null;
  media_urls: string[];
}

export interface CheckInList {
  items: CheckIn[];
  page: number;
  page_size: number;
  total: number;
  has_next: boolean;
}

export interface Wish {
  wid: string;
  title: string;
  description?: string | null;
  category?: string | null;
  status: string;
  priority: number;
  target_date?: string | null;
  author_uid: string;
  author_nickname: string;
  completed_at?: string | null;
  completed_by_uid?: string | null;
  completed_by_nickname?: string | null;
  created_at: string;
}

export interface WishCreate {
  title: string;
  description?: string | null;
  category?: string | null;
  target_date?: string | null;
  priority: number;
}

export interface WishList {
  items: Wish[];
  total: number;
  pending: number;
  completed: number;
}

export interface QuestionAnswer {
  aid?: string | null;
  author_uid: string;
  author_nickname: string;
  is_self: boolean;
  answered: boolean;
  content_visible: boolean;
  content?: string | null;
  created_at?: string | null;
  updated_at?: string | null;
}

export interface DailyQuestion {
  qid: string;
  question_date: string;
  prompt: string;
  author_uid: string;
  author_nickname: string;
  revealed: boolean;
  answered_count: number;
  partner_count: number;
  answers: QuestionAnswer[];
  created_at: string;
  updated_at: string;
}

export interface TodayQuestion {
  item?: DailyQuestion | null;
}

export interface QuestionCreate {
  prompt: string;
}

export interface QuestionAnswerBody {
  content: string;
}

// Achievements / taps / AI

export interface CoupleLevel {
  level: number;
  title: string;
  points: number;
  next_level_points?: number | null;
  next_level_title?: string | null;
  progress_percent: number;
}

export interface BadgeProgress {
  code: string;
  name: string;
  description: string;
  icon: string;
  category: string;
  tier: string;
  achieved: boolean;
  current: number;
  next_target?: number | null;
}

export interface Achievements {
  generated_at: string;
  stats: Record<string, number>;
  level: CoupleLevel;
  badges: BadgeProgress[];
}

export interface Tap {
  tid: string;
  kind: string;
  from_uid: string;
  from_nickname: string;
  to_uid: string;
  to_nickname: string;
  created_at: string;
}

export interface TapCreate {
  kind: string;
}

export interface TapList {
  items: Tap[];
  total_kept: number;
}

export interface AIStatus {
  enabled: boolean;
  chat_model?: string | null;
  embedding_model?: string | null;
  features: string[];
}

export interface PolishRequest {
  content: string;
  mode: string;
}

export interface PolishResponse {
  text: string;
}

export interface SemanticSearchRequest {
  query: string;
  top_k: number;
}

export interface SemanticSearchResult {
  aid: string;
  title: string;
  snippet: string;
  score: number;
  updated_at?: string | null;
}

export interface SemanticSearchResponse {
  query: string;
  results: SemanticSearchResult[];
  indexed_count: number;
}

export interface MonthlyReportAIRequest {
  year: number;
  month: number;
}

export interface MonthlyReportAIResponse {
  year: number;
  month: number;
  text: string;
}

export interface QuestionsRequest {
  count: number;
}

export interface QuestionsResponse {
  questions: string[];
}

// Care / account

export interface VaultMeta {
  initialized: boolean;
  salt?: string | null;
  kdf?: string | null;
  kdf_hash?: string | null;
  iterations?: number | null;
  algo?: string | null;
  verifier_iv?: string | null;
  verifier_cipher?: string | null;
}

export interface VaultSetup {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
}

export interface VaultEntry {
  vid: string;
  iv: string;
  ciphertext: string;
  author_uid: string;
  created_at: string;
  updated_at: string;
}

export interface VaultCipherBody {
  iv: string;
  ciphertext: string;
  expected_key_salt?: string;
}

export interface VaultEnvelope {
  title: string;
  body: string;
}

export interface VaultRekeyEntry {
  vid: string;
  iv: string;
  ciphertext: string;
  expected_updated_at?: string;
}

export interface VaultRekey {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
  entries: VaultRekeyEntry[];
}

export interface Period {
  pcid: string;
  start_date: string;
  end_date?: string | null;
  note?: string | null;
  length_days?: number | null;
  author_uid: string;
  author_nickname: string;
  created_at: string;
}

export interface PeriodUpsert {
  start_date: string;
  end_date?: string | null;
  note?: string | null;
}

export interface PeriodList {
  items: Period[];
  total: number;
}

export interface PeriodSummary {
  cycle_count: number;
  avg_cycle_days?: number | null;
  avg_period_days?: number | null;
  last_start?: string | null;
  last_end?: string | null;
  predicted_next_start?: string | null;
  predicted_days_until?: number | null;
  phase: string;
}

export interface FootprintCity {
  city: string;
  count: number;
  first_at?: string | null;
  last_at?: string | null;
}

export interface FootprintRecent {
  city: string;
  author_nickname: string;
  created_at: string;
}

export interface Footprints {
  cities: FootprintCity[];
  total_cities: number;
  total_checkins: number;
  recent: FootprintRecent[];
}

export interface MonthlyStats {
  checkins: number;
  moods: number;
  questions: number;
  answers: number;
  chat_messages: number;
  wishes_created: number;
  wishes_completed: number;
  plans_created: number;
  plans_completed: number;
  reminders_created: number;
}

export interface MoodCount {
  mood: string;
  emoji?: string | null;
  count: number;
}

export interface ReportHighlight {
  kind: string;
  title: string;
  subtitle?: string | null;
  occurred_at?: string | null;
}

export interface MonthlyReport {
  year: number;
  month: number;
  start_date: string;
  end_date: string;
  generated_at: string;
  stats: MonthlyStats;
  top_moods: MoodCount[];
  highlights: ReportHighlight[];
}

export interface AnnualStats {
  articles: number;
  albums: number;
  photos: number;
  checkins: number;
  messages: number;
  songs_played: number;
  songs_minutes: number;
  capsules_created: number;
  wishes_completed: number;
}

export interface AnnualMonth {
  month: number;
  articles: number;
  songs: number;
  checkins: number;
}

export interface TopSong {
  song_id: string;
  name: string;
  artists?: string[] | null;
  cover_url?: string | null;
  play_count: number;
}

export interface AnnualReport {
  year: number;
  couple_since?: string | null;
  days_together: number;
  stats: AnnualStats;
  monthly: AnnualMonth[];
  top_songs: TopSong[];
  highlights: string[];
}

export interface RecycleItem {
  id: string;
  type: string;
  title: string;
  deleted_at: string;
}

export interface RecycleList {
  items: RecycleItem[];
  total: number;
}

export interface PrivacyCounts {
  'public'?: number | null;
  signed_in?: number | null;
  partners?: number | null;
  author_only?: number | null;
  password?: number | null;
  end_to_end_encrypted?: number | null;
  server_readable?: number | null;
  server_masked?: number | null;
}

export interface PrivacyModule {
  key: string;
  label: string;
  total: number;
  access?: PrivacyCounts | null;
  protection?: PrivacyCounts | null;
  manage_path?: string | null;
  note?: string | null;
}

export interface PrivacyEncryption {
  scope: string;
  label: string;
  initialized: boolean;
  algorithm?: string | null;
  kdf?: string | null;
  iterations?: number | null;
  item_count: number;
  encrypted_count: number;
  manage_path?: string | null;
}

export interface PrivacyAccount {
  uid: string;
  nickname: string;
  last_login_at?: string | null;
  last_login_ip?: string | null;
  password_changed_at?: string | null;
  session_version: number;
}

export interface PrivacySummary {
  generated_at: string;
  totals?: PrivacyCounts | null;
  protection?: PrivacyCounts | null;
  modules: PrivacyModule[];
  encryption: PrivacyEncryption[];
  account: PrivacyAccount;
}

export interface SecurityProfile {
  uid: string;
  username: string;
  nickname: string;
  role: string;
  login_failed_count: number;
  login_freeze_until?: string | null;
  password_changed_at?: string | null;
  session_version: number;
  last_login_ip?: string | null;
  last_login_at?: string | null;
}

export interface SecurityUserList {
  items: SecurityProfile[];
  total: number;
}

export interface LoginDevice {
  did: string;
  device_name: string;
  ip?: string | null;
  user_agent?: string | null;
  first_seen_at?: string | null;
  last_login_at?: string | null;
}

export interface TotpSetup {
  secret: string;
  uri: string;
}

export interface TotpStatus {
  enabled: boolean;
  recovery_codes_remaining: number;
}

export interface TotpEnabled {
  enabled: boolean;
  recovery_codes: string[];
}

export interface SiteSettings {
  site_name: string;
  love_start_date?: string | null;
  allow_registration: boolean;
  partner_a_avatar?: string | null;
  partner_b_avatar?: string | null;
}

export interface SettingsPutBody {
  site_name?: string;
  love_start_date?: string;
  allow_registration?: boolean;
  partner_a_avatar?: string;
  partner_b_avatar?: string;
}

export interface ChangePasswordBody {
  old_password: string;
  new_password: string;
}

export interface ConfirmBody {
  confirm: boolean;
}

export interface TotpCodeBody {
  code: string;
}

export interface TotpDisableBody {
  code: string;
  password: string;
}

// Route params
export interface ArticleDetailParam {
  aid: string;
}

export interface ArticleEditorParam {
  aid?: string;
}

export interface ArticleVersionsParam {
  aid: string;
}

export interface AlbumDetailParam {
  albId: string;
}

export interface AlbumEditorParam {
  albId?: string;
}

export interface GameBoardParam {
  game: string;
}

// Listen / watch

export interface SongMeta {
  song_id: string;
  name: string;
  artists?: string[] | null;
  album?: string | null;
  duration_ms?: number | null;
  cover_url?: string | null;
}

export interface ListenCurrent {
  song_id?: string | null;
  song_meta?: SongMeta | null;
  paused: boolean;
  position_ms: number;
  started_by?: string | null;
  event_seq?: number | null;
  server_ts_ms?: number | null;
}

export interface ListenPartner {
  user_uid: string;
  nickname: string;
  netease_logged_in: boolean;
}

export interface ListenState {
  event_seq: number;
  current?: ListenCurrent | null;
  queue: SongMeta[];
  partners: ListenPartner[];
}

export interface SongSearch {
  items: SongMeta[];
  page: number;
  page_size: number;
  has_next: boolean;
}

export interface SongUrl {
  song_id: string;
  url?: string | null;
  expires_at_ms?: number | null;
  provider?: string | null;
  error_kind?: string | null;
}

export interface SongLyricLine {
  time_ms: number;
  text: string;
  trans?: string | null;
}

export interface SongLyric {
  song_id: string;
  lines: SongLyricLine[];
  kind: string;
}

export interface ListenHistoryRow {
  song_id: string;
  name: string;
  artists?: string[] | null;
  album?: string | null;
  duration_ms?: number | null;
  cover_url?: string | null;
  played_at_ms: number;
  started_by_uid: string;
}

export interface ListenHistoryList {
  items: ListenHistoryRow[];
}

export interface ToplistItem {
  toplist_id: string;
  name: string;
  cover_url?: string | null;
  update_frequency?: string | null;
  track_count: number;
}

export interface ToplistList {
  items: ToplistItem[];
}

export interface SongMetaList {
  items: SongMeta[];
}

export interface CookieImport {
  cookie: string;
}

export interface WatchBookmark {
  bid: string;
  position_ms: number;
  label: string;
  created_at: string;
  created_by_uid: string;
}

export interface WatchSource {
  wsid: string;
  title: string;
  kind: string;
  url: string;
  poster_url?: string | null;
  size_bytes?: number | null;
  author_uid: string;
  author_nickname: string;
  created_at: string;
  last_position_ms?: number | null;
  last_viewed_at?: string | null;
  bookmarks: WatchBookmark[];
}

export interface WatchSourceList {
  items: WatchSource[];
  total: number;
}

export interface WatchSourceCreate {
  title: string;
  url: string;
  poster_url?: string | null;
}

export interface WatchBookmarkPayload {
  bid: string;
  position_ms: number;
  label: string;
  created_at: string;
  created_by_uid: string;
}

export interface WatchSourcePatch {
  last_position_ms?: number;
  bookmarks?: WatchBookmarkPayload[];
}

export interface WatchPartner {
  user_uid: string;
  nickname: string;
  online: boolean;
}

export interface WatchCurrent {
  source_wsid?: string | null;
  source_url?: string | null;
  source_title?: string | null;
  source_kind?: string | null;
  paused: boolean;
  position_ms: number;
  rate: number;
  started_by?: string | null;
  event_seq?: number | null;
  server_ts_ms?: number | null;
}

export interface WatchState {
  current?: WatchCurrent | null;
  partners: WatchPartner[];
}

// Games / draw / canvas

export interface GamePlayer {
  uid: string;
  nickname: string;
  color?: string | null;
  online: boolean;
}

export interface GameLastMove {
  x: number;
  y: number;
  color?: number | null;
}

export interface GameState {
  game_key: string;
  phase?: string | null;
  size?: number | null;
  cells?: number[] | null;
  cols?: number | null;
  rows?: number | null;
  tiles?: number[] | null;
  states?: number[] | null;
  icons?: string[] | null;
  pending?: number[] | null;
  black_score?: number | null;
  white_score?: number | null;
  turn?: string | null;
  turn_uid?: string | null;
  winner?: string | null;
  win_line?: number[][] | null;
  legal_moves?: number[][] | null;
  last_move?: GameLastMove | null;
  move_count?: number | null;
  black_uid?: string | null;
  white_uid?: string | null;
  started_by?: string | null;
  end_reason?: string | null;
  undo_request_by?: string | null;
  seq?: number | null;
  server_ts_ms?: number | null;
  players?: GamePlayer[] | null;
}

export interface GameMatch {
  gmid: string;
  game_key: string;
  black_uid?: string | null;
  black_nickname?: string | null;
  white_uid?: string | null;
  white_nickname?: string | null;
  winner_uid?: string | null;
  is_draw: boolean;
  end_reason?: string | null;
  move_count?: number | null;
  created_at: string;
}

export interface PlayerStat {
  uid: string;
  nickname: string;
  wins: number;
}

export interface MatchList {
  items: GameMatch[];
  total: number;
  draws: number;
  stats: PlayerStat[];
}

export interface StrokeSeg {
  sid: string;
  x0: number;
  y0: number;
  x1: number;
  y1: number;
  color: string;
  size: number;
  eraser?: boolean;
}

export interface Stroke {
  sid: string;
  segs: StrokeSeg[];
}

export interface DrawGuess {
  uid: string;
  text: string;
  correct: boolean;
  ts_ms: number;
}

export interface DrawState {
  game_key?: string | null;
  phase: string;
  a_uid?: string | null;
  b_uid?: string | null;
  drawer_uid?: string | null;
  round?: number | null;
  total_rounds?: number | null;
  scores?: Record<string, number> | null;
  word_len?: number | null;
  word_mask?: string | null;
  revealed_word?: string | null;
  round_started_ms?: number | null;
  round_deadline_ms?: number | null;
  round_duration_sec?: number | null;
  guesses?: DrawGuess[] | null;
  round_winner_uid?: string | null;
  winner_uid?: string | null;
  seq?: number | null;
  server_ts_ms?: number | null;
}

export interface CanvasCollaborator {
  user_uid: string;
  nickname: string;
  stroke_count: number;
}

export interface CanvasArtwork {
  caid: string;
  title?: string | null;
  width: number;
  height: number;
  stroke_count: number;
  author_uid: string;
  author_nickname: string;
  thumb_data_url?: string | null;
  strokes_json?: string | null;
  created_at: string;
  updated_at: string;
  collaborators: CanvasCollaborator[];
}

export interface CanvasPage {
  items: CanvasArtwork[];
  total: number;
  has_next: boolean;
}

export interface StrokeDocument {
  width: number;
  height: number;
  strokes: Stroke[];
}

export interface CanvasSave {
  title?: string;
  strokes_json: string;
  thumb_data_url: string;
  width: number;
  height: number;
  idempotency_key: string;
}

// Life

export interface Coupon {
  cpid: string;
  title: string;
  description?: string | null;
  icon?: string | null;
  status: string;
  author_uid: string;
  author_nickname: string;
  is_mine: boolean;
  redeemed_at?: string | null;
  redeemed_by_uid?: string | null;
  redeemed_by_nickname?: string | null;
  created_at: string;
}

export interface CouponCreate {
  title: string;
  description?: string | null;
  icon?: string | null;
}

export interface CouponList {
  items: Coupon[];
  total: number;
  active: number;
  redeemed: number;
}

export interface LedgerEntry {
  leid: string;
  title: string;
  note?: string | null;
  amount_cents: number;
  category?: string | null;
  split_type: string;
  spent_on: string;
  payer_uid: string;
  payer_nickname: string;
  author_uid: string;
  author_nickname: string;
  created_at: string;
}

export interface LedgerUpsert {
  title: string;
  amount_cents: number;
  note?: string | null;
  category?: string | null;
  payer: string;
  split_type: string;
  spent_on: string;
}

export interface PayerBreakdown {
  uid: string;
  nickname: string;
  paid_cents: number;
}

export interface CategoryBreakdown {
  category: string;
  amount_cents: number;
}

export interface LedgerBalance {
  settled: boolean;
  debtor_uid?: string | null;
  debtor_nickname?: string | null;
  creditor_uid?: string | null;
  creditor_nickname?: string | null;
  amount_cents: number;
}

export interface LedgerSummary {
  month: string;
  total_spent_cents: number;
  entry_count: number;
  by_payer: PayerBreakdown[];
  by_category: CategoryBreakdown[];
  balance: LedgerBalance;
}

export interface LedgerPageResponse {
  items: LedgerEntry[];
  total: number;
  page: number;
  page_size: number;
  has_next: boolean;
}

export interface Reminder {
  rid: string;
  title: string;
  note?: string | null;
  remind_at: string;
  audience: string;
  is_due: boolean;
  is_done: boolean;
  author_uid: string;
  author_nickname: string;
  done_at?: string | null;
  done_by_uid?: string | null;
  done_by_nickname?: string | null;
  created_at: string;
  updated_at: string;
}

export interface ReminderUpsert {
  title: string;
  note?: string | null;
  remind_at: string;
  audience: string;
}

export interface ReminderList {
  items: Reminder[];
  total: number;
  active: number;
  done: number;
  due: number;
}

export interface PlanChecklistItem {
  key?: string | null;
  text: string;
  done: boolean;
}

export interface Plan {
  pid: string;
  title: string;
  description?: string | null;
  location?: string | null;
  plan_date?: string | null;
  status: string;
  priority: number;
  checklist: PlanChecklistItem[];
  author_uid: string;
  author_nickname: string;
  completed_at?: string | null;
  completed_by_uid?: string | null;
  completed_by_nickname?: string | null;
  created_at: string;
  updated_at: string;
}

export interface PlanUpsert {
  title: string;
  description?: string | null;
  location?: string | null;
  plan_date?: string | null;
  priority?: number;
  checklist?: PlanChecklistItem[];
  status?: string;
}

export interface PlanList {
  items: Plan[];
  total: number;
  active: number;
  completed: number;
  cancelled: number;
}

export interface WsEnvelope {
  type?: string;
  payload?: Object | null;
  event_seq?: number | null;
  origin_uid?: string | null;
  server_ts_ms?: number | null;
}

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
    const fixedNow = nowMs !== undefined ? nowMs : null;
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
        const loopNow = fixedNow !== null ? fixedNow : Date.now();
        const due = this.dueItems(loopNow, skipped);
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
            const failureNow = fixedNow !== null ? fixedNow : Date.now();
            this.handleFailure(item, error as RetryableErrorLike, failureNow, classifier);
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
