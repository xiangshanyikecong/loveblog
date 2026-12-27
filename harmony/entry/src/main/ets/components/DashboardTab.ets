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
import { ACTION_MESSAGE_CREATE, DataEvents, OutboxEvents } from '../app/AppEnv';
import { Dashboard, Event, OnThisDay, OnThisDayYear } from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
  IconBadge,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  TopBar
} from '../design/Components';

@Component
export struct DashboardTab {
  @State loading: boolean = true;
  @State error: string = '';
  @State dashboard: Dashboard | null = null;
  @State onThisDay: OnThisDay | null = null;
  @State clockDays: number = 0;
  @State clockHms: string = '00:00:00';
  @State refreshing: boolean = false;

  private clockBaseSeconds: number = 0;
  private clockFetchedAt: number = 0;
  private timerId: number = -1;
  private dataSubs: number[] = [];
  private outboxSub: number = -1;
  private refreshSeq: number = 0;

  aboutToAppear(): void {
    this.subscribeEvents();
    this.refresh(true);
    this.timerId = setInterval(() => {
      this.updateClock();
    }, 1000);
  }

  aboutToDisappear(): void {
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    this.unsubscribeEvents();
  }

  private subscribeEvents(): void {
    const topics: string[] = ['events', 'articles', 'albums', 'messages'];
    for (const topic of topics) {
      this.dataSubs.push(DataEvents.on(topic, () => {
        this.refresh(false);
      }));
    }
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_MESSAGE_CREATE)) {
        this.refresh(false);
      }
    });
  }

  private unsubscribeEvents(): void {
    for (const id of this.dataSubs) {
      DataEvents.off(id);
    }
    this.dataSubs = [];
    if (this.outboxSub !== -1) {
      OutboxEvents.unsubscribe(this.outboxSub);
      this.outboxSub = -1;
    }
  }

  private updateClock(): void {
    if (this.clockFetchedAt === 0) {
      return;
    }
    const elapsed = Math.max(0, Math.floor((Date.now() - this.clockFetchedAt) / 1000));
    const total = this.clockBaseSeconds + elapsed;
    const days = Math.floor(total / 86400);
    const hours = Math.floor((total % 86400) / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const seconds = total % 60;
    this.clockDays = days;
    const hh = hours < 10 ? `0${hours}` : `${hours}`;
    const mm = minutes < 10 ? `0${minutes}` : `${minutes}`;
    const ss = seconds < 10 ? `0${seconds}` : `${seconds}`;
    this.clockHms = `${hh}:${mm}:${ss}`;
  }

  async refresh(syncClock: boolean = true): Promise<void> {
    const seq = ++this.refreshSeq;
    if (this.dashboard === null) {
      this.loading = true;
    }
    try {
      const data = await AppEnv.getInstance().api.get<Dashboard>('/dashboard');
      if (seq !== this.refreshSeq) {
        return;
      }
      this.dashboard = data;
      this.error = '';
      if (syncClock || this.clockFetchedAt === 0) {
        if (data.love_clock_active === true) {
          const clock = data.love_clock;
          this.clockBaseSeconds = ((clock.days * 24 + clock.hours) * 60 + clock.minutes) * 60 + clock.seconds;
          this.clockFetchedAt = Date.now();
          this.updateClock();
        } else {
          this.clockBaseSeconds = 0;
          this.clockFetchedAt = 0;
          this.clockDays = 0;
          this.clockHms = '00:00:00';
        }
      }
      try {
        const onThisDay = await AppEnv.getInstance().api.get<OnThisDay>('/memories/on-this-day');
        if (seq !== this.refreshSeq) {
          return;
        }
        this.onThisDay = onThisDay;
      } catch (memoryError) {
        if (seq === this.refreshSeq) {
          this.onThisDay = null;
        }
      }
    } catch (loadError) {
      if (seq === this.refreshSeq) {
        this.error = '加载失败，请稍后重试';
      }
    } finally {
      if (seq === this.refreshSeq) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private async onPullRefresh(): Promise<void> {
    await this.refresh(true);
  }

  private buildYears(): OnThisDayYearView[] {
    const out: OnThisDayYearView[] = [];
    if (this.onThisDay === null) {
      return out;
    }
    for (const year of this.onThisDay.years) {
      const view = new OnThisDayYearView();
      view.year = year.year;
      for (const article of year.articles.slice(0, 2)) {
        view.articleTitles.push(article.title);
      }
      for (const album of year.albums.slice(0, 2)) {
        view.albumTitles.push(album.title);
      }
      for (const song of year.songs.slice(0, 2)) {
        view.songTitles.push(song.name);
      }
      out.push(view);
    }
    return out;
  }

  private buildEvents(): DashboardEventView[] {
    const out: DashboardEventView[] = [];
    if (this.dashboard === null) {
      return out;
    }
    for (const event of this.dashboard.recent_events) {
      const view = new DashboardEventView();
      view.id = event.eid;
      view.title = event.title;
      view.date = event.date;
      view.important = event.is_important;
      if (event.next_occurrence_days !== null && event.next_occurrence_days !== undefined) {
        view.daysText = event.next_occurrence_days === 0 ? '就是今天' : `${event.next_occurrence_days} 天后`;
      }
      out.push(view);
    }
    return out;
  }

  @Builder
  private clockCard() {
    Stack() {
      Column()
        .width(150)
        .height(150)
        .borderRadius(75)
        .backgroundColor('#24FFFFFF')
        .position({ x: '64%', y: -38 })
      Column()
        .width(90)
        .height(90)
        .borderRadius(45)
        .backgroundColor('#1CFFFFFF')
        .position({ x: '-8%', y: '72%' })
      Column({ space: 10 }) {
        Row({ space: 7 }) {
          AppIcon({ name: 'heartbeat', iconSize: 16, color: '#F2FFFFFF', strokeWidth: 2 })
          Text('我们的恋爱时钟')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#F2FFFFFF')
            .letterSpacing(0.4)
        }
        .alignItems(VerticalAlign.Center)
        Row({ space: 6 }) {
          Text(`${this.clockDays}`)
            .fontSize(56)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
          Text('天')
            .fontSize(17)
            .fontColor('#E6FFFFFF')
            .margin({ bottom: 12 })
        }
        .alignItems(VerticalAlign.Bottom)
        Row({ space: 6 }) {
          AppIcon({ name: 'clock', iconSize: 13, color: '#E6FFFFFF', strokeWidth: 2 })
          Text(this.clockHms)
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .fontColor('#F2FFFFFF')
            .letterSpacing(0.6)
        }
        .alignItems(VerticalAlign.Center)
        .padding({ left: 14, right: 16, top: 6, bottom: 6 })
        .backgroundColor('#33FFFFFF')
        .borderRadius(18)
      }
      .width('100%')
      .padding({ top: 24, bottom: 24 })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .clip(true)
    .borderRadius(24)
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
    })
    .shadow({ radius: 18, color: '#38F25C85', offsetX: 0, offsetY: 8 })
  }

  @Builder
  private statCell(label: string, value: number, icon: string, tone: string) {
    Column({ space: 7 }) {
      IconBadge({ name: icon, tone: tone, boxSize: 32, iconSize: 16 })
      Text(`${value}`)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.love_text'))
      Text(label)
        .fontSize(11)
        .fontColor($r('app.color.love_secondary'))
    }
    .layoutWeight(1)
    .padding({ top: 12, bottom: 12 })
    .backgroundColor($r('app.color.love_background'))
    .borderRadius(16)
    .border({ width: 1, color: $r('app.color.love_outline') })
  }

  @Builder
  private pageContent() {
    Scroll() {
      Column({ space: 16 }) {
        Row({ space: 12 }) {
          Column({ space: 5 }) {
            Text('欢迎回到我们的小屋')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_text'))
            Text('记录属于两个人的每一天')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          IconBadge({ name: 'heart', tone: 'rose', boxSize: 46, iconSize: 22, filled: true })
        }
        .alignItems(VerticalAlign.Center)
        .width('100%')
        .padding({ top: 6 })

        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.dashboard === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.dashboard !== null) {
          this.clockCard()

          LoveSoftCard() {
            LoveSectionTitle({ text: '内容统计' })
            Row({ space: 8 }) {
              this.statCell('文章', this.dashboard.stats.article_count, 'article', 'primary')
              this.statCell('相册', this.dashboard.stats.album_count, 'image', 'lavender')
              this.statCell('纪念日', this.dashboard.stats.event_count, 'calendar', 'peach')
              this.statCell('留言', this.dashboard.stats.message_count, 'message', 'mint')
            }
            .width('100%')
            .margin({ top: 12 })
          }

          if (this.onThisDay !== null && this.onThisDay.years.length > 0) {
            LoveSoftCard() {
              Row({ space: 10 }) {
                IconBadge({ name: 'history', tone: 'lavender', boxSize: 30, iconSize: 16 })
                LoveSectionTitle({ text: '那年今日' })
              }
              .width('100%')
              Column({ space: 14 }) {
                ForEach(this.buildYears(), (year: OnThisDayYearView) => {
                  Column({ space: 7 }) {
                    Text(`${year.year} 年`)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                    ForEach(year.articleTitles, (title: string, index: number) => {
                      Row({ space: 7 }) {
                        AppIcon({ name: 'article', iconSize: 14, color: $r('app.color.love_secondary'), strokeWidth: 1.8 })
                        Text(title)
                          .fontSize(13)
                          .fontColor($r('app.color.love_text'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .width('100%')
                    }, (title: string, index: number) => `article-${index}-${title}`)
                    ForEach(year.albumTitles, (title: string, index: number) => {
                      Row({ space: 7 }) {
                        AppIcon({ name: 'image', iconSize: 14, color: $r('app.color.love_secondary'), strokeWidth: 1.8 })
                        Text(title)
                          .fontSize(13)
                          .fontColor($r('app.color.love_text'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .width('100%')
                    }, (title: string, index: number) => `album-${index}-${title}`)
                    ForEach(year.songTitles, (name: string, index: number) => {
                      Row({ space: 7 }) {
                        AppIcon({ name: 'music', iconSize: 14, color: $r('app.color.love_secondary'), strokeWidth: 1.8 })
                        Text(name)
                          .fontSize(13)
                          .fontColor($r('app.color.love_text'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .width('100%')
                    }, (name: string, index: number) => `song-${index}-${name}`)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .width('100%')
                }, (year: OnThisDayYearView) => `${year.year}`)
              }
              .width('100%')
              .margin({ top: 12 })
              Text(`共 ${this.onThisDay.totals.articles} 篇文章 · ${this.onThisDay.totals.albums} 个相册 · ${this.onThisDay.totals.songs} 首歌`)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
                .margin({ top: 10 })
            }
          }

          Column({ space: 10 }) {
            LoveSectionTitle({ text: '近期纪念日' })
            if (this.dashboard.recent_events.length === 0) {
              LoveSoftCard() {
                Row({ space: 10 }) {
                  IconBadge({ name: 'calendar', tone: 'secondary', boxSize: 34, iconSize: 17 })
                  Text('还没有纪念日，去「纪念日」页添加你们的第一个重要日子吧。')
                    .fontSize(13)
                    .fontColor($r('app.color.love_secondary'))
                    .lineHeight(20)
                    .layoutWeight(1)
                }
                .width('100%')
              }
            } else {
              ForEach(this.buildEvents(), (event: DashboardEventView) => {
                LoveSoftCard() {
                  Row({ space: 12 }) {
                    IconBadge({ name: 'calendar', tone: event.important ? 'peach' : 'primary', boxSize: 38, iconSize: 18 })
                    Column({ space: 4 }) {
                      Row({ space: 6 }) {
                        Text(event.title)
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.love_text'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (event.important) {
                          AppIcon({ name: 'star', iconSize: 13, color: $r('app.color.love_peach'), strokeWidth: 1.8, filled: true })
                        }
                      }
                      .alignItems(VerticalAlign.Center)
                      Text(event.date)
                        .fontSize(12)
                        .fontColor($r('app.color.love_secondary'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (event.daysText.length > 0) {
                      LovePill({ text: event.daysText, tone: 'primary' })
                    }
                  }
                  .alignItems(VerticalAlign.Center)
                  .width('100%')
                }
              }, (event: DashboardEventView) => event.id)
            }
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
      TopBar({ title: '首页' })
      Refresh({ refreshing: $$this.refreshing }) {
        this.pageContent()
      }
      .onRefreshing(() => {
        this.onPullRefresh();
      })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}

class OnThisDayYearView {
  year: number = 0;
  articleTitles: string[] = [];
  albumTitles: string[] = [];
  songTitles: string[] = [];
}

class DashboardEventView {
  id: string = '';
  title: string = '';
  date: string = '';
  important: boolean = false;
  daysText: string = '';
}
