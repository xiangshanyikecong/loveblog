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

import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { CookieParser } from '../core/Format';
import type { ParsedCookie, StoredCookie } from '../core/Format';

function toBytes(value: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(value);
}

function fromBytes(value: Uint8Array): string {
  const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return decoder.decodeToString(value, { stream: false });
}

export class SecureStore {
  private static readonly ALIAS: string = 'lovejournal.session.v1';

  static async save(secret: string): Promise<boolean> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, toBytes(SecureStore.ALIAS));
      const update: asset.AssetMap = new Map();
      update.set(asset.Tag.SECRET, toBytes(secret));
      await asset.update(query, update);
      return true;
    } catch (updateError) {
      // Alias does not exist yet; fall through to add.
    }
    try {
      const attrs: asset.AssetMap = new Map();
      attrs.set(asset.Tag.ALIAS, toBytes(SecureStore.ALIAS));
      attrs.set(asset.Tag.SECRET, toBytes(secret));
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      await asset.add(attrs);
      return true;
    } catch (addError) {
      return false;
    }
  }

  static async load(): Promise<string | null> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, toBytes(SecureStore.ALIAS));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const result: Array<asset.AssetMap> = await asset.query(query);
      if (result.length === 0) {
        return null;
      }
      const secret: Uint8Array = result[0].get(asset.Tag.SECRET) as Uint8Array;
      if (secret === undefined || secret === null) {
        return null;
      }
      return fromBytes(secret);
    } catch (error) {
      return null;
    }
  }

  static async remove(): Promise<void> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, toBytes(SecureStore.ALIAS));
      await asset.remove(query);
    } catch (error) {
      // 24000002 is AssetStoreKit's documented NOT_FOUND code; surface every other failure.
      if ((error as BusinessError).code === 24000002) {
        return;
      }
      const failure = error as BusinessError;
      const message = failure.message !== undefined && failure.message.length > 0
        ? failure.message
        : 'secure storage removal failed';
      throw new Error(message);
    }
  }
}


export class CookieJar {
  private static cookies: StoredCookie[] = [];
  private static account: string = '';
  private static loaded: boolean = false;
  private static loadPromise: Promise<void> | null = null;
  private static epoch: number = 0;
  private static writeChain: Promise<void> = Promise.resolve();

  static async load(apiBase: string): Promise<void> {
    if (apiBase.length === 0) {
      return;
    }
    if (CookieJar.loaded && CookieJar.account === apiBase) {
      return;
    }
    if (CookieJar.loadPromise !== null && CookieJar.account === apiBase) {
      await CookieJar.loadPromise;
      return;
    }
    if (CookieJar.account !== apiBase) {
      CookieJar.epoch += 1;
      CookieJar.account = apiBase;
      CookieJar.cookies = [];
      CookieJar.loaded = false;
      CookieJar.loadPromise = null;
    }
    const epoch = CookieJar.epoch;
    const task = CookieJar.loadInternal(apiBase, epoch);
    CookieJar.loadPromise = task;
    await task;
    if (CookieJar.loadPromise === task) {
      CookieJar.loadPromise = null;
    }
  }

  private static async loadInternal(apiBase: string, epoch: number): Promise<void> {
    const blob = await SecureStore.load();
    if (CookieJar.account !== apiBase || CookieJar.epoch !== epoch || CookieJar.loaded) {
      return;
    }
    CookieJar.cookies = blob !== null ? CookieParser.deserialize(blob, apiBase) : [];
    CookieJar.loaded = true;
  }

  static epochFor(apiBase: string): number {
    return CookieJar.account === apiBase ? CookieJar.epoch : -1;
  }

  static headerFor(apiBase: string): string {
    if (apiBase.length === 0 || CookieJar.account !== apiBase) {
      return '';
    }
    return CookieParser.toHeader(CookieJar.cookies);
  }

  static absorb(apiBase: string, expectedEpoch: number, headerJson: string, rawCookies: string): void {
    if (apiBase.length === 0 || expectedEpoch < 0) {
      return;
    }
    if (CookieJar.account !== apiBase || CookieJar.epoch !== expectedEpoch) {
      return;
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
    const account = CookieJar.account;
    const blob = CookieParser.serialize(CookieJar.cookies, account);
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      if (epoch !== CookieJar.epoch || account !== CookieJar.account) {
        return;
      }
      await SecureStore.save(blob);
    }).catch(() => {
      // Secure storage is best-effort; the in-memory jar keeps this session alive.
    });
  }

  static async flush(): Promise<void> {
    if (CookieJar.account.length === 0) {
      return;
    }
    const epoch = CookieJar.epoch;
    const account = CookieJar.account;
    const blob = CookieParser.serialize(CookieJar.cookies, account);
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      if (epoch !== CookieJar.epoch || account !== CookieJar.account) {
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

  static switchAccount(apiBase: string): void {
    if (apiBase.length === 0 || CookieJar.account === apiBase) {
      return;
    }
    CookieJar.reset();
    CookieJar.account = apiBase;
    CookieJar.loaded = true;
    CookieJar.queueRemoval();
  }

  private static queueRemoval(): void {
    CookieJar.writeChain = CookieJar.writeChain.then(async () => {
      try {
        await CookieJar.removeStored();
      } catch (error) {
        // The next account's save overwrites the alias; a failed removal must not block writes.
      }
    });
  }

  private static async removeStored(): Promise<void> {
    let lastError: Error | null = null;
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        await SecureStore.remove();
        return;
      } catch (error) {
        lastError = error as Error;
        if (attempt < 2) {
          await CookieJar.delay(100 * (attempt + 1));
        }
      }
    }
    throw lastError !== null ? lastError : new Error('secure storage removal failed');
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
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
    const task = CookieJar.writeChain.catch(() => {
      // Previous writes failing must not prevent deletion of stored credentials.
    }).then(async () => {
      await CookieJar.removeStored();
    });
    CookieJar.writeChain = task.catch(() => {
      // Queue stays usable after a propagated clear failure.
    });
    await task;
  }
}
