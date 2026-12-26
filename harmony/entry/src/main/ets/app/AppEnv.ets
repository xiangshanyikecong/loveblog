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

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { ApiClient } from '../net/ApiClient';
import { ServerSettings } from './ServerSettings';
import { SessionStore } from './SessionStore';
import { OutboxSyncer } from './OutboxSyncer';

export class AppEnv {
  private static instance: AppEnv | null = null;
  private static appContext: common.UIAbilityContext | null = null;

  readonly api: ApiClient;
  readonly session: SessionStore;
  readonly outbox: OutboxSyncer;

  private constructor(pref: preferences.Preferences) {
    this.api = new ApiClient();
    this.session = new SessionStore(this.api);
    this.outbox = new OutboxSyncer(this.api, this.session, pref);
    this.api.onSessionExpired = () => {
      this.session.markSessionExpired();
    };
  }

  static init(context: common.UIAbilityContext): void {
    AppEnv.appContext = context;
    ServerSettings.init(context);
    let pref: preferences.Preferences;
    try {
      pref = preferences.getPreferencesSync(context, { name: 'love_state' });
    } catch (error) {
      pref = preferences.getPreferencesSync(context, { name: 'love_state_fallback' });
    }
    if (AppEnv.instance === null) {
      AppEnv.instance = new AppEnv(pref);
    }
    AppEnv.instance.session.initStorage();
  }

  static getInstance(): AppEnv {
    if (AppEnv.instance === null) {
      throw new Error('AppEnv has not been initialized');
    }
    return AppEnv.instance;
  }

  static context(): common.UIAbilityContext {
    if (AppEnv.appContext === null) {
      throw new Error('Application context is unavailable');
    }
    return AppEnv.appContext;
  }

  static onForeground(): void {
    if (AppEnv.instance === null) {
      return;
    }
    if (AppEnv.instance.session.state === 'loggedIn') {
      AppEnv.instance.outbox.drainIfNeeded();
    }
  }
}
