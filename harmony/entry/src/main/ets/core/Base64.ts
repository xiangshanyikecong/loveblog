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
