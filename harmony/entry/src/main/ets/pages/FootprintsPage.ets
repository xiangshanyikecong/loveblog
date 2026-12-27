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
  FootprintCity,
  FootprintRecent,
  Footprints
} from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
  LoveEmptyState,
  LoveErrorView,
  LoveLoadingView,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader
} from '../design/Components';

@Entry
@Component
struct FootprintsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State data: Footprints | null = null;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.data === null) {
      this.loading = true;
    }
    try {
      this.data = await AppEnv.getInstance().api.get<Footprints>('/cottage/footprints');
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private dateRange(city: FootprintCity): string {
    const first = city.first_at !== null && city.first_at !== undefined
      ? Format.formatDate(Format.parseServerDate(city.first_at) ?? Date.now()) : '';
    const last = city.last_at !== null && city.last_at !== undefined
      ? Format.formatDate(Format.parseServerDate(city.last_at) ?? Date.now()) : '';
    if (first.length === 0 && last.length === 0) {
      return '';
    }
    if (first === last) {
      return first;
    }
    return `${first} ~ ${last}`;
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
          LoveSoftCard() {
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Text(`${this.data.total_cities}`)
                  .fontSize(26)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.love_primary'))
                Text('去过的城市')
                  .fontSize(12)
                  .fontColor($r('app.color.love_secondary'))
              }
              .layoutWeight(1)
              Column({ space: 3 }) {
                Text(`${this.data.total_checkins}`)
                  .fontSize(26)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.love_primary'))
                Text('报备打卡')
                  .fontSize(12)
                  .fontColor($r('app.color.love_secondary'))
              }
              .layoutWeight(1)
            }
            .width('100%')
          }

          if (this.data.cities.length === 0) {
            LoveEmptyState({ icon: 'map', title: '还没有足迹', message: '报备并解析出城市后，这里会点亮你们的足迹。' })
          } else {
            LoveSoftCard() {
              Column({ space: 8 }) {
                LoveSectionTitle({ text: '城市足迹榜' })
                ForEach(this.data.cities, (city: FootprintCity, index: number) => {
                  Row({ space: 10 }) {
                    Stack() {
                      if (index <= 2) {
                        AppIcon({
                          name: index === 0 ? 'crown' : 'star',
                          iconSize: 18,
                          color: index === 0 ? $r('app.color.love_gold') : $r('app.color.love_peach'),
                          strokeWidth: 1.8,
                          filled: index !== 0
                        })
                      } else {
                        Text(`${index + 1}`)
                          .fontSize(13)
                          .fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.love_secondary'))
                      }
                    }
                    .width(28)
                    .alignContent(Alignment.Center)
                    Column({ space: 2 }) {
                      Row({ space: 6 }) {
                        Text(city.city)
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.love_text'))
                        if (index === 0) {
                          Text('最常去')
                            .fontSize(10)
                            .fontColor($r('app.color.love_peach'))
                        }
                      }
                      Text(this.dateRange(city))
                        .fontSize(11)
                        .fontColor($r('app.color.love_secondary'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text(`${city.count} 次`)
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                  }
                  .width('100%')
                  .padding({ top: 5, bottom: 5 })
                }, (city: FootprintCity) => city.city)
              }
              .width('100%')
            }
          }

          if (this.data.recent.length > 0) {
            LoveSoftCard() {
              Column({ space: 8 }) {
                LoveSectionTitle({ text: '最近足迹' })
                ForEach(this.data.recent, (item: FootprintRecent) => {
                  Row({ space: 8 }) {
                    AppIcon({ name: 'map-pin', iconSize: 14, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
                    Text(`${item.author_nickname} 在 ${item.city}`)
                      .fontSize(13)
                      .fontColor($r('app.color.love_text'))
                      .layoutWeight(1)
                    Text(Format.formatDate(Format.parseServerDate(item.created_at) ?? Date.now()))
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .width('100%')
                  .padding({ top: 3, bottom: 3 })
                }, (item: FootprintRecent) => `${item.city}-${item.author_nickname}-${item.created_at}`)
              }
              .width('100%')
            }
          }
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
      PageHeader({ title: '恋爱足迹' })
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
