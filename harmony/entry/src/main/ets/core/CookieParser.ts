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
