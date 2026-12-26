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

import { router } from '@kit.ArkUI';

export class AppNav {
  static push(url: string, params?: Object): void {
    if (params !== undefined) {
      router.pushUrl({ url: url, params: params }).catch(() => {
        // Navigation failures leave the user on the current screen.
      });
      return;
    }
    router.pushUrl({ url: url }).catch(() => {
      // Navigation failures leave the user on the current screen.
    });
  }

  static back(): void {
    router.back();
  }

  static params(): Object | null {
    try {
      const raw = router.getParams();
      if (raw === undefined || raw === null) {
        return null;
      }
      return raw as Object;
    } catch (error) {
      return null;
    }
  }

  static resetToRoot(): void {
    const state = router.getState();
    router.clear();
    if (state !== undefined && state !== null && state.path === 'pages/Index') {
      return;
    }
    router.replaceUrl({ url: 'pages/Index' }).catch(() => {
      // The root screen also reacts to AppStorage changes.
    });
  }
}
