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
import { ApiError } from '../core/Format';
import {
  Achievements,
  BadgeProgress,
  CoupleLevel
} from '../core/Format';
import {
  AppIcon,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader
} from '../design/Components';

interface StatLabel {
  key: string;
  label: string;
}

const STAT_LABELS: StatLabel[] = [
  { key: 'love_days', label: '恋爱天数' },
  { key: 'articles', label: '文章' },
  { key: 'albums', label: '相册' },
  { key: 'album_media', label: '照片/视频' },
  { key: 'moments', label: '动态' },
  { key: 'capsules', label: '时间胶囊' },
  { key: 'checkins', label: '报备' },
  { key: 'checkin_streak_days', label: '连续报备' },
  { key: 'moods', label: '心情打卡' },
  { key: 'mood_streak_days', label: '连续心情' },
  { key: 'chat_messages', label: '悄悄话' },
  { key: 'games_played', label: '游戏对局' },
  { key: 'wishes_total', label: '心愿总数' },
  { key: 'wishes_completed', label: '完成心愿' },
  { key: 'songs_played', label: '一起听歌' }
];

@Entry
@Component
struct AchievementsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State data: Achievements | null = null;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.data === null) {
      this.loading = true;
    }
    try {
      this.data = await AppEnv.getInstance().api.get<Achievements>('/cottage/achievements');
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private statValue(key: string): number {
    if (this.data === null) {
      return 0;
    }
    const value = this.data.stats[key];
    return value !== undefined ? value : 0;
  }

  private tierLabel(tier: string): string {
    if (tier === 'gold') return '金';
    if (tier === 'silver') return '银';
    if (tier === 'bronze') return '铜';
    return '未解锁';
  }

  private tierTone(tier: string): string {
    if (tier === 'gold' || tier === 'silver' || tier === 'bronze') {
      return tier;
    }
    return 'secondary';
  }

  @Builder
  private levelCard(level: CoupleLevel) {
    Column({ space: 9 }) {
      Row() {
        Row({ space: 6 }) {
          AppIcon({ name: 'sparkles', iconSize: 15, color: '#E6FFFFFF', strokeWidth: 1.9 })
          Text('情侣等级')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#E6FFFFFF')
        }
        .alignItems(VerticalAlign.Center)
        .layoutWeight(1)
        Text(`Lv.${level.level}`)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 3, bottom: 3 })
          .backgroundColor('#33FFFFFF')
          .borderRadius(12)
      }
      .width('100%')
      Text(level.title)
        .fontSize(32)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(`成长值 ${level.points}`)
        .fontSize(13)
        .fontColor('#E6FFFFFF')
      Row() {
        Row()
          .width(`${Math.max(0, Math.min(100, level.progress_percent))}%`)
          .height(8)
          .backgroundColor('#E6FFFFFF')
          .borderRadius(4)
      }
      .width('100%')
      .height(8)
      .backgroundColor('#40FFFFFF')
      .borderRadius(4)
      if (level.next_level_title !== null && level.next_level_title !== undefined &&
        level.next_level_points !== null && level.next_level_points !== undefined) {
        Text(`距离 ${level.next_level_title} 还需 ${Math.max(0, level.next_level_points - level.points)} 成长值`)
          .fontSize(11)
          .fontColor('#D9FFFFFF')
      } else {
        Text('已达到最高等级')
          .fontSize(11)
          .fontColor('#D9FFFFFF')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(18)
    .borderRadius(20)
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
    })
    .shadow({ radius: 12, color: '#4DFF5C8A', offsetX: 0, offsetY: 4 })
  }

  @Builder
  private badgeCell(badge: BadgeProgress) {
    Column({ space: 6 }) {
      Text(badge.icon)
        .fontSize(24)
        .opacity(badge.achieved ? 1 : 0.4)
      Text(badge.name)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(badge.achieved ? $r('app.color.love_text') : $r('app.color.love_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (badge.achieved) {
        LovePill({ text: this.tierLabel(badge.tier), tone: this.tierTone(badge.tier) })
      } else if (badge.next_target !== null && badge.next_target !== undefined && badge.next_target > 0) {
        Text(`${badge.current}/${badge.next_target}`)
          .fontSize(11)
          .fontColor($r('app.color.love_secondary'))
      } else {
        Text('—')
          .fontSize(11)
          .fontColor($r('app.color.love_secondary'))
      }
    }
    .width('32%')
    .padding({ top: 10, bottom: 10, left: 4, right: 4 })
    .margin({ bottom: 10 })
    .backgroundColor($r('app.color.love_background'))
    .borderRadius(14)
    .border({ width: 1, color: $r('app.color.love_outline') })
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.data === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.data !== null) {
          this.levelCard(this.data.level)

          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '情侣数据' })
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
                ForEach(STAT_LABELS, (stat: StatLabel) => {
                  Column({ space: 2 }) {
                    Text(`${this.statValue(stat.key)}`)
                      .fontSize(18)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.love_primary'))
                    Text(stat.label)
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('32%')
                  .padding({ top: 4, bottom: 8 })
                }, (stat: StatLabel) => stat.key)
              }
              .width('100%')
            }
            .width('100%')
          }

          Column({ space: 8 }) {
            LoveSectionTitle({ text: '徽章收藏' })
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
              ForEach(this.data.badges, (badge: BadgeProgress) => {
                this.badgeCell(badge)
              }, (badge: BadgeProgress) => badge.code)
            }
            .width('100%')
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  build() {
    Column() {
      PageHeader({ title: '成就与等级' })
      Refresh({ refreshing: $$this.refreshing }) {
        this.pageBody()
      }
      .onRefreshing(() => {
        this.refresh();
      })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
