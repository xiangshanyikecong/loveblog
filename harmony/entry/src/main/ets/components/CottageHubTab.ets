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
import { Tap, TapCreate, TapList } from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
  CARD_SHADOW_COLOR,
  IconBadge,
  LoveErrorBanner,
  LoveSoftCard,
  TINT_PRIMARY,
  TINT_ROSE,
  TopBar
} from '../design/Components';

interface HubFeature {
  icon: string;
  title: string;
  subtitle: string;
  route: string;
  tone: string;
}

const HUB_FEATURES: HubFeature[] = [
  { icon: 'message', title: '悄悄话', subtitle: '只属于你们的私密聊天', route: 'pages/CottageChatPage', tone: 'rose' },
  { icon: 'cloud-sun', title: '心情打卡', subtitle: '记录彼此今天的心情', route: 'pages/MoodPage', tone: 'peach' },
  { icon: 'map-pin', title: '报备', subtitle: '分享此刻在哪里', route: 'pages/CheckInPage', tone: 'lavender' },
  { icon: 'heart', title: '心愿单', subtitle: '一起想做的事', route: 'pages/WishesPage', tone: 'primary' },
  { icon: 'mail', title: '每日一问', subtitle: '盲答后互相揭晓', route: 'pages/QuestionsPage', tone: 'lavender' },
  { icon: 'trophy', title: '成就与等级', subtitle: '情侣等级与徽章', route: 'pages/AchievementsPage', tone: 'gold' },
  { icon: 'tv', title: '一起看', subtitle: '同步观影与片库', route: 'pages/WatchPage', tone: 'mint' },
  { icon: 'gamepad', title: '一起玩', subtitle: '五种棋牌与你画我猜', route: 'pages/GamesPage', tone: 'primary' },
  { icon: 'headphones', title: '一起听', subtitle: '同步听歌与歌词', route: 'pages/ListenPage', tone: 'mint' },
  { icon: 'ticket', title: '兑换券', subtitle: '写下一张心愿券', route: 'pages/CouponsPage', tone: 'peach' },
  { icon: 'bell', title: '提醒', subtitle: '重要日子与待办提醒', route: 'pages/RemindersPage', tone: 'lavender' },
  { icon: 'calendar', title: '共同计划', subtitle: '清单与进度', route: 'pages/PlansPage', tone: 'primary' },
  { icon: 'wallet', title: '情侣账本', subtitle: '共同开支与 AA 结算', route: 'pages/LedgerPage', tone: 'gold' },
  { icon: 'chart', title: '月报年报', subtitle: '回顾一起走过的日子', route: 'pages/ReportsPage', tone: 'mint' },
  { icon: 'map', title: '恋爱足迹', subtitle: '去过的城市与打卡', route: 'pages/FootprintsPage', tone: 'lavender' },
  { icon: 'flower', title: '生理期关怀', subtitle: '记录与周期预测', route: 'pages/PeriodPage', tone: 'rose' },
  { icon: 'vault', title: '保险箱', subtitle: '端到端加密的私密条目', route: 'pages/VaultPage', tone: 'secondary' },
  { icon: 'scroll', title: '留言板', subtitle: '公开或私密的留言', route: 'pages/BoardMessagesPage', tone: 'mint' }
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
  private tapButton(label: string, icon: string, kind: string, tinted: boolean) {
    Row({ space: 6 }) {
      AppIcon({
        name: icon,
        iconSize: 16,
        color: tinted ? $r('app.color.love_rose') : $r('app.color.love_primary'),
        strokeWidth: 2
      })
      Text(this.tapSending ? '发送中…' : label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(tinted ? $r('app.color.love_rose') : $r('app.color.love_primary'))
    }
    .justifyContent(FlexAlign.Center)
    .height(40)
    .layoutWeight(1)
    .backgroundColor(tinted ? TINT_ROSE : TINT_PRIMARY)
    .borderRadius(20)
    .opacity(this.tapSending ? 0.55 : 1)
    .onClick(() => {
      this.sendTap(kind);
    })
  }

  @Builder
  private tapsCard() {
    LoveSoftCard() {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          IconBadge({ name: 'hand', tone: 'peach', boxSize: 42, iconSize: 21 })
          Column({ space: 4 }) {
            Text('轻触回应')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_text'))
            if (this.recentTap !== null) {
              Text(this.recentTapText())
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            } else {
              Text('想念对方时，轻轻敲一敲或送上一颗心跳。')
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Stack() {
            AppIcon({ name: 'heart', iconSize: 18, color: $r('app.color.love_rose'), strokeWidth: 1.8, filled: true })
          }
          .width(36)
          .height(36)
          .backgroundColor(TINT_ROSE)
          .borderRadius(18)
        }
        .alignItems(VerticalAlign.Center)
        .width('100%')

        LoveErrorBanner({ message: this.tapError })
        Row({ space: 10 }) {
          this.tapButton('敲一敲', 'hand-tap', 'tap', false)
          this.tapButton('心跳', 'heartbeat', 'heartbeat', true)
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private featureCard(feature: HubFeature) {
    Column({ space: 9 }) {
      Row() {
        IconBadge({ name: feature.icon, tone: feature.tone, boxSize: 38, iconSize: 19 })
        Blank()
        AppIcon({ name: 'chevron-right', iconSize: 15, color: $r('app.color.love_secondary'), strokeWidth: 2 })
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      Text(feature.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .width('100%')
      Text(feature.subtitle)
        .fontSize(11)
        .fontColor($r('app.color.love_secondary'))
        .lineHeight(16)
        .minFontSize(10)
        .maxFontSize(11)
        .maxLines(2)
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('48.5%')
    .padding(14)
    .margin({ bottom: 12 })
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(20)
    .border({ width: 1, color: $r('app.color.love_outline') })
    .shadow({ radius: 10, color: CARD_SHADOW_COLOR, offsetX: 0, offsetY: 3 })
    .onClick(() => {
      AppNav.push(feature.route);
    })
  }

  build() {
    Column() {
      TopBar({ title: '小屋' })
      Scroll() {
        Column({ space: 14 }) {
          this.tapsCard()
          Column({ space: 4 }) {
            Row({ space: 8 }) {
              Column()
                .width(3)
                .height(16)
                .borderRadius(2)
                .backgroundColor($r('app.color.love_primary'))
              Text('互动小屋')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.love_text'))
            }
            .alignItems(VerticalAlign.Center)
            Text('两个人专属的互动与生活模块')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ top: 2, bottom: 2 })

          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Start }) {
            ForEach(HUB_FEATURES, (feature: HubFeature) => {
              this.featureCard(feature)
            }, (feature: HubFeature) => feature.route)
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 20 })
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
