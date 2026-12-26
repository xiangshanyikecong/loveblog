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

import { preferences } from '@kit.ArkData';
import BuildProfile from 'BuildProfile';
import { common } from '@kit.AbilityKit';
import { ServerAddress } from '../core/ServerAddress';
import { CookieJar } from './CookieJar';

export class ServerSettings {
  private static readonly KEY_API_BASE: string = 'love.server.apiBase';
  private static pref: preferences.Preferences | null = null;
  private static apiBaseValue: string = '';

  static init(context: common.Context): void {
    try {
      ServerSettings.pref = preferences.getPreferencesSync(context, { name: 'love_settings' });
      const stored = ServerSettings.pref.getSync(ServerSettings.KEY_API_BASE, '') as string;
      ServerSettings.apiBaseValue = stored;
    } catch (error) {
      ServerSettings.pref = null;
      ServerSettings.apiBaseValue = '';
    }
  }

  static get apiBase(): string {
    return ServerSettings.apiBaseValue;
  }

  static get isConfigured(): boolean {
    return ServerSettings.apiBaseValue.length > 0;
  }

  static get displayAddress(): string {
    return ServerAddress.stripApiVersion(ServerSettings.apiBaseValue);
  }

  static get allowCleartext(): boolean {
    return BuildProfile.DEBUG;
  }

  static validateInput(raw: string): string | null {
    return ServerAddress.validateAddressInput(raw, ServerSettings.allowCleartext);
  }

  static setAddress(raw: string): string {
    const normalized = ServerAddress.normalize(raw);
    const previous = ServerSettings.apiBaseValue;
    if (normalized.length > 0 && normalized !== previous) {
      CookieJar.clear().catch(() => {
        // Clearing a missing secure entry is harmless.
      });
    }
    ServerSettings.apiBaseValue = normalized;
    if (ServerSettings.pref !== null) {
      try {
        ServerSettings.pref.putSync(ServerSettings.KEY_API_BASE, normalized);
        ServerSettings.pref.flush().catch(() => {
          // In-memory value remains authoritative for this run.
        });
      } catch (error) {
        // Keep the normalized address in memory even if persistence fails.
      }
    }
    return normalized;
  }

  static get healthBase(): string {
    return ServerAddress.stripApiVersion(ServerSettings.apiBaseValue);
  }

  static get mediaBase(): string {
    return ServerAddress.stripMediaApiPrefix(ServerSettings.apiBaseValue);
  }

  static webSocketUrl(path: string): string {
    return ServerAddress.webSocketUrl(ServerSettings.apiBaseValue, path);
  }

  static mediaUrl(path: string | null | undefined): string {
    return ServerAddress.mediaUrl(ServerSettings.apiBaseValue, path);
  }

  static thumbnailPathPublic(path: string): string {
    return ServerAddress.thumbnailPath(path);
  }
}
