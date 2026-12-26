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

import { ApiClient } from '../net/ApiClient';
import { ApiError } from '../net/ApiError';
import { UserProfile } from '../core/Models';
import { ServerSettings } from './ServerSettings';
import { CookieJar } from './CookieJar';
import { AppNav } from './Navigation';

export class SessionStore {
  state: string = 'restoring';
  profile: UserProfile | null = null;
  private readonly api: ApiClient;

  constructor(api: ApiClient) {
    this.api = api;
  }

  private publishState(): void {
    AppStorage.setOrCreate<string>('loveSessionState', this.state);
    AppStorage.setOrCreate<string>('loveProfileUid', this.profile !== null ? this.profile.uid : '');
    AppStorage.setOrCreate<string>('loveProfileUsername', this.profile !== null ? this.profile.username : '');
    AppStorage.setOrCreate<string>('loveProfileNickname', this.profile !== null ? this.profile.nickname : '');
    AppStorage.setOrCreate<string>('loveProfileRole', this.profile !== null ? this.profile.role : '');
    AppStorage.setOrCreate<string>('loveProfileAvatar', this.profile !== null && this.profile.avatar !== null && this.profile.avatar !== undefined ? this.profile.avatar : '');
  }

  initStorage(): void {
    this.publishState();
  }

  async restoreSession(): Promise<void> {
    this.state = 'restoring';
    this.profile = null;
    this.publishState();
    if (!ServerSettings.isConfigured) {
      this.state = 'loggedOut';
      this.publishState();
      return;
    }
    await CookieJar.load(ServerSettings.apiBase);
    if (!CookieJar.hasCookies()) {
      this.state = 'loggedOut';
      this.publishState();
      return;
    }
    try {
      const profile = await this.api.get<UserProfile>('/auth/me');
      this.profile = profile;
      this.state = 'loggedIn';
      this.publishState();
    } catch (error) {
      if (error instanceof ApiError && error.kind === 'http' && (error.status === 401 || error.status === 403)) {
        try {
          await CookieJar.clear();
        } catch (clearError) {
          // Local memory state must still drop the rejected session.
        }
      }
      this.profile = null;
      this.state = 'loggedOut';
      this.publishState();
    }
  }

  async handleLoginSuccess(profile: UserProfile): Promise<void> {
    await CookieJar.flush();
    this.profile = profile;
    this.state = 'loggedIn';
    this.publishState();
  }

  updateProfile(profile: UserProfile): void {
    this.profile = profile;
    this.publishState();
  }

  markSessionExpired(): void {
    if (this.state === 'loggedOut') {
      return;
    }
    CookieJar.clear().catch(() => {
      // Local memory state is already cleared.
    });
    this.profile = null;
    this.state = 'loggedOut';
    this.publishState();
    AppNav.resetToRoot();
  }

  async logout(): Promise<void> {
    try {
      await this.api.postVoid('/auth/logout');
    } catch (error) {
      // Best effort: local state must clear even when offline.
    }
    let clearError: Error | null = null;
    try {
      await CookieJar.clear();
    } catch (error) {
      clearError = error as Error;
    }
    this.profile = null;
    this.state = 'loggedOut';
    this.publishState();
    AppNav.resetToRoot();
    if (clearError !== null) {
      throw clearError;
    }
  }
}
