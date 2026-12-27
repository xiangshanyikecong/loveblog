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
import { DashboardTab } from './DashboardTab';
import { EventsTab } from './EventsTab';
import { ArticlesTab } from './ArticlesTab';
import { AlbumsTab } from './AlbumsTab';
import { CottageHubTab } from './CottageHubTab';
import { AppIcon, TINT_PRIMARY } from '../design/Components';

@Component
export struct MainTabs {
  @State currentIndex: number = 0;

  aboutToAppear(): void {
    AppEnv.getInstance().outbox.drainIfNeeded();
  }

  @Builder
  private tabBuilder(index: number, title: string, icon: string) {
    Column({ space: 3 }) {
      Stack() {
        AppIcon({
          name: icon,
          iconSize: 21,
          color: this.currentIndex === index ? $r('app.color.love_primary') : $r('app.color.love_secondary'),
          strokeWidth: this.currentIndex === index ? 2.1 : 1.8,
          filled: false
        })
      }
      .width(46)
      .height(27)
      .backgroundColor(this.currentIndex === index ? TINT_PRIMARY : Color.Transparent)
      .borderRadius(14)
      Text(title)
        .fontSize(10)
        .fontWeight(this.currentIndex === index ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.currentIndex === index ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
        .letterSpacing(0.2)
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_surface'))
  }

  build() {
    Tabs({ barPosition: BarPosition.End, index: this.currentIndex }) {
      TabContent() {
        DashboardTab()
      }
      .tabBar(this.tabBuilder(0, '首页', 'home'))

      TabContent() {
        EventsTab()
      }
      .tabBar(this.tabBuilder(1, '纪念日', 'calendar'))

      TabContent() {
        ArticlesTab()
      }
      .tabBar(this.tabBuilder(2, '文章', 'article'))

      TabContent() {
        AlbumsTab()
      }
      .tabBar(this.tabBuilder(3, '相册', 'image'))

      TabContent() {
        CottageHubTab()
      }
      .tabBar(this.tabBuilder(4, '小屋', 'leaf'))
    }
    .barHeight(62)
    .barMode(BarMode.Fixed)
    .barBackgroundColor($r('app.color.love_surface'))
    .divider({
      strokeWidth: 1,
      color: $r('app.color.love_outline')
    })
    .scrollable(false)
    .animationDuration(0)
    .onChange((index: number) => {
      this.currentIndex = index;
    })
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
