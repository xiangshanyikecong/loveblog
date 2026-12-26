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
import { AppNav } from '../app/SessionStore';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { Tap, TapCreate, TapList } from '../core/Models';
import { Format } from '../core/Format';
import {
  LoveErrorBanner,
  LovePill,
  LoveSoftCard,
  TopBar
} from '../design/Components';

interface HubFeature {
  emoji: string;
  title: string;
  subtitle: string;
  route: string;
  tone: string;
}

const HUB_FEATURES: HubFeature[] = [
  { emoji: '💬', title: '悄悄话', subtitle: '只属于你们的私密聊天', route: 'pages/CottageChatPage', tone: 'rose' },
  { emoji: '🌤️', title: '心情打卡', subtitle: '记录彼此今天的心情', route: 'pages/MoodPage', tone: 'peach' },
  { emoji: '📍', title: '报备', subtitle: '分享此刻在哪里', route: 'pages/CheckInPage', tone: 'lavender' },
  { emoji: '💝', title: '心愿单', subtitle: '一起想做的事', route: 'pages/WishesPage', tone: 'primary' },
  { emoji: '💌', title: '每日一问', subtitle: '盲答后互相揭晓', route: 'pages/QuestionsPage', tone: 'lavender' },
  { emoji: '🏆', title: '成就与等级', subtitle: '情侣等级与徽章', route: 'pages/AchievementsPage', tone: 'gold' },
  { emoji: '📺', title: '一起看', subtitle: '同步观影与片库', route: 'pages/WatchPage', tone: 'mint' },
  { emoji: '🎮', title: '一起玩', subtitle: '五种棋牌与你画我猜', route: 'pages/GamesPage', tone: 'primary' },
  { emoji: '🎧', title: '一起听', subtitle: '同步听歌与歌词', route: 'pages/ListenPage', tone: 'mint' },
  { emoji: '🎟️', title: '兑换券', subtitle: '写下一张心愿券', route: 'pages/CouponsPage', tone: 'peach' },
  { emoji: '🔔', title: '提醒', subtitle: '重要日子与待办提醒', route: 'pages/RemindersPage', tone: 'lavender' },
  { emoji: '🗓️', title: '共同计划', subtitle: '清单与进度', route: 'pages/PlansPage', tone: 'primary' },
  { emoji: '💰', title: '情侣账本', subtitle: '共同开支与 AA 结算', route: 'pages/LedgerPage', tone: 'gold' },
  { emoji: '📊', title: '月报年报', subtitle: '回顾一起走过的日子', route: 'pages/ReportsPage', tone: 'mint' },
  { emoji: '🗺️', title: '恋爱足迹', subtitle: '去过的城市与打卡', route: 'pages/FootprintsPage', tone: 'lavender' },
  { emoji: '🌸', title: '生理期关怀', subtitle: '记录与周期预测', route: 'pages/PeriodPage', tone: 'rose' },
  { emoji: '🔐', title: '保险箱', subtitle: '端到端加密的私密条目', route: 'pages/VaultPage', tone: 'secondary' },
  { emoji: '💬', title: '留言板', subtitle: '公开或私密的留言', route: 'pages/BoardMessagesPage', tone: 'mint' }
];

@Component
export struct CottageHubTab {
  @State recentTap: Tap | null = null;
  @State tapSending: boolean = false;
  @State tapError: string = '';
  @State loaded: boolean = false;

  aboutToAppear(): void {
    this.loadRecentTap();
  }

  async loadRecentTap(): Promise<void> {
    try {
      const list = await AppEnv.getInstance().api.get<TapList>(
        '/cottage/taps/recent', [new QueryParam('limit', '5')]
      );
      this.recentTap = list.items.length > 0 ? list.items[0] : null;
      this.tapError = '';
    } catch (error) {
      // Decorative banner on the hub; background failures stay quiet.
    } finally {
      this.loaded = true;
    }
  }

  async sendTap(kind: string): Promise<void> {
    if (this.tapSending) {
      return;
    }
    this.tapSending = true;
    this.tapError = '';
    const body: TapCreate = { kind: kind };
    try {
      const tap = await AppEnv.getInstance().api.post<Tap>('/cottage/taps', body);
      this.recentTap = tap;
    } catch (error) {
      this.tapError = ApiError.describe(error as Object);
    } finally {
      this.tapSending = false;
    }
  }

  private recentTapText(): string {
    const tap = this.recentTap;
    if (tap === null) {
      return '';
    }
    const ms = Format.parseServerDate(tap.created_at) ?? Date.now();
    const action = tap.kind === 'heartbeat' ? '心跳了一下' : '敲了敲';
    return `${tap.from_nickname} ${Format.relative(ms)} ${action} ${tap.to_nickname}`;
  }

  @Builder
  private tapsCard() {
    LoveSoftCard() {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text('👋 轻触回应')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Text('♥')
            .fontSize(16)
            .fontColor($r('app.color.love_rose'))
        }
        .width('100%')
        if (this.recentTap !== null) {
          Text(this.recentTapText())
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        } else {
          Text('想念对方时，轻轻敲一敲或送上一颗心跳。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        LoveErrorBanner({ message: this.tapError })
        Row({ space: 10 }) {
          Button(this.tapSending ? '发送中…' : '👆 敲一敲', { type: ButtonType.Capsule })
            .fontSize(14)
            .fontColor($r('app.color.love_primary'))
            .backgroundColor('#1FB44A6F')
            .height(38)
            .layoutWeight(1)
            .enabled(!this.tapSending)
            .onClick(() => {
              this.sendTap('tap');
            })
          Button(this.tapSending ? '发送中…' : '💓 心跳', { type: ButtonType.Capsule })
            .fontSize(14)
            .fontColor($r('app.color.love_primary'))
            .backgroundColor('#1FB44A6F')
            .height(38)
            .layoutWeight(1)
            .enabled(!this.tapSending)
            .onClick(() => {
              this.sendTap('heartbeat');
            })
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private featureCard(feature: HubFeature) {
    Column({ space: 7 }) {
      Row() {
        Text(feature.emoji)
          .fontSize(23)
        Blank()
        Text('›')
          .fontSize(20)
          .fontColor($r('app.color.love_secondary'))
      }
      .width('100%')
      Text(feature.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .width('100%')
      Text(feature.subtitle)
        .fontSize(11)
        .fontColor($r('app.color.love_secondary'))
        .maxLines(2)
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('48.5%')
    .padding(14)
    .margin({ bottom: 12 })
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(20)
    .shadow({ radius: 8, color: '#10000000', offsetX: 0, offsetY: 2 })
    .onClick(() => {
      AppNav.push(feature.route);
    })
  }

  build() {
    Column() {
      TopBar({ title: '小屋' })
      Scroll() {
        Column({ space: 12 }) {
          this.tapsCard()
          Column({ space: 4 }) {
            Text('互动小屋')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_text'))
            Text('两个人专属的互动与生活模块')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ bottom: 2 })

          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Start }) {
            ForEach(HUB_FEATURES, (feature: HubFeature) => {
              this.featureCard(feature)
            }, (feature: HubFeature) => feature.route)
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
