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

import { CookieParser } from '../core/CookieParser';
import type { ParsedCookie, StoredCookie } from '../core/CookieParser';
import { SecureStore } from './SecureStore';

export class CookieJar {
  private static cookies: StoredCookie[] = [];
  private static account: string = '';
  private static loaded: boolean = false;
  private static loadPromise: Promise<void> | null = null;
  private static epoch: number = 0;
  private static writeChain: Promise<void> = Promise.resolve();

  static async load(apiBase: string): Promise<void> {
    if (CookieJar.loaded && CookieJar.account === apiBase) {
      return;
    }
    if (CookieJar.loadPromise !== null && CookieJar.account === apiBase) {
      await CookieJar.loadPromise;
      return;
    }
    CookieJar.account = apiBase;
    CookieJar.cookies = [];
    CookieJar.loaded = false;
    const task = CookieJar.loadInternal(apiBase);
    CookieJar.loadPromise = task;
    await task;
    if (CookieJar.loadPromise === task) {
      CookieJar.loadPromise = null;
    }
  }

  private static async loadInternal(apiBase: string): Promise<void> {
    const blob = await SecureStore.load();
    if (CookieJar.account !== apiBase || CookieJar.loaded) {
      return;
    }
    CookieJar.cookies = blob !== null ? CookieParser.deserialize(blob, apiBase) : [];
    CookieJar.loaded = true;
  }

  static absorb(apiBase: string, headerJson: string, rawCookies: string): void {
    if (apiBase.length === 0) {
      return;
    }
    if (CookieJar.account !== apiBase) {
      CookieJar.epoch += 1;
      CookieJar.account = apiBase;
      CookieJar.cookies = [];
      CookieJar.loaded = true;
    }
    const updates: ParsedCookie[] = CookieParser.extract(headerJson, rawCookies);
    if (updates.length === 0) {
      return;
    }
    CookieJar.cookies = CookieParser.merge(CookieJar.cookies, updates);
    CookieJar.persist();
  }

  private static persist(): void {
    if (CookieJar.account.length === 0) {
      return;
    }
    const epoch = CookieJar.epoch;
    const blob = CookieParser.serialize(CookieJar.cookies, CookieJar.account);
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      if (epoch !== CookieJar.epoch) {
        return;
      }
      await SecureStore.save(blob);
    }).catch(() => {
      // Secure storage is best-effort; the in-memory jar keeps this session alive.
    });
  }

  static header(): string {
    return CookieParser.toHeader(CookieJar.cookies);
  }

  static async flush(): Promise<void> {
    if (CookieJar.account.length === 0) {
      return;
    }
    const epoch = CookieJar.epoch;
    const blob = CookieParser.serialize(CookieJar.cookies, CookieJar.account);
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      if (epoch !== CookieJar.epoch) {
        return;
      }
      await SecureStore.save(blob);
    }).catch(() => {
      // Persistence failure keeps the in-memory session usable.
    });
    await CookieJar.writeChain;
  }

  static hasCookies(): boolean {
    return CookieJar.cookies.length > 0;
  }

  static reset(): void {
    CookieJar.epoch += 1;
    CookieJar.cookies = [];
    CookieJar.account = '';
    CookieJar.loaded = false;
    CookieJar.loadPromise = null;
  }

  static async clear(): Promise<void> {
    CookieJar.reset();
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      await SecureStore.remove();
    }).catch(() => {
      // Missing alias is already the desired state.
    });
    await CookieJar.writeChain;
  }
}
