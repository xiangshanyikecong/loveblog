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
  if (segments[segments.length - 1].toLowerCase() === 'v1') {
    return segments;
  }
  const out = segments.slice();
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
    const explicitPort = originalPort !== null && originalPort !== schemeDefaultPort(parsed.scheme);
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
