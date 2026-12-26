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
