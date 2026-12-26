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
      // Missing alias is already the desired state.
    }
  }
}
