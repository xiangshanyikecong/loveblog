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

import { AppEnv } from '../app/AppEnv';
import { MediaService } from '../net/MediaService';
import { LoginView } from '../components/LoginView';
import { MainTabs } from '../components/MainTabs';

@Entry
@Component
struct Index {
  @StorageLink('loveSessionState') @Watch('onSessionStateChanged') sessionState: string = 'restoring';

  onSessionStateChanged(): void {
    if (this.sessionState !== 'loggedIn') {
      MediaService.evictPixelMapCache();
    }
  }

  aboutToAppear(): void {
    if (this.sessionState === 'restoring') {
      AppEnv.getInstance().session.restoreSession();
    }
  }

  build() {
    Stack() {
      if (this.sessionState === 'loggedIn') {
        MainTabs()
      } else if (this.sessionState === 'loggedOut') {
        LoginView()
      } else {
        Column({ space: 14 }) {
          Text('♥')
            .fontSize(46)
            .fontColor($r('app.color.love_rose'))
          Text('正在恢复会话…')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
