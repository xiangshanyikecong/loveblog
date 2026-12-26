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
import { ACTION_MESSAGE_CREATE, DataEvents, OutboxEvents } from '../app/OutboxSyncer';
import { Dashboard, Event, OnThisDay, OnThisDayYear } from '../core/Models';
import { Format } from '../core/Format';
import { LoveErrorView, LoveLoadingView, LovePill, LoveSectionTitle, LoveSoftCard, TopBar } from '../design/Components';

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
        const clock = data.love_clock;
        const nextBase = ((clock.days * 24 + clock.hours) * 60 + clock.minutes) * 60 + clock.seconds;
        const projected = this.clockFetchedAt > 0
          ? this.clockBaseSeconds + Math.max(0, Math.floor((Date.now() - this.clockFetchedAt) / 1000))
          : -1;
        if (nextBase >= projected) {
          this.clockBaseSeconds = nextBase;
          this.clockFetchedAt = Date.now();
          this.updateClock();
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
    Column({ space: 10 }) {
      Text('♥ 我们的恋爱时钟')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#E6FFFFFF')
      Row({ space: 6 }) {
        Text(`${this.clockDays}`)
          .fontSize(52)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
        Text('天')
          .fontSize(17)
          .fontColor('#E6FFFFFF')
          .margin({ bottom: 10 })
      }
      .alignItems(VerticalAlign.Bottom)
      Text(this.clockHms)
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .fontColor('#D9FFFFFF')
        .padding({ left: 14, right: 14, top: 4, bottom: 4 })
        .backgroundColor('#33FFFFFF')
        .borderRadius(18)
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
    .alignItems(HorizontalAlign.Center)
    .borderRadius(20)
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
    })
    .shadow({ radius: 12, color: '#4DFF5C8A', offsetX: 0, offsetY: 4 })
  }

  @Builder
  private statCell(label: string, value: number) {
    Column({ space: 4 }) {
      Text(`${value}`)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.love_primary'))
      Text(label)
        .fontSize(11)
        .fontColor($r('app.color.love_secondary'))
    }
    .layoutWeight(1)
    .padding({ top: 10, bottom: 10 })
    .backgroundColor($r('app.color.love_background'))
    .borderRadius(14)
  }

  @Builder
  private pageContent() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 6 }) {
          Text('欢迎回到我们的小屋')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
          Text('记录属于两个人的每一天')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        .padding({ top: 8 })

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
              this.statCell('文章', this.dashboard.stats.article_count)
              this.statCell('相册', this.dashboard.stats.album_count)
              this.statCell('纪念日', this.dashboard.stats.event_count)
              this.statCell('留言', this.dashboard.stats.message_count)
            }
            .width('100%')
          }

          if (this.onThisDay !== null && this.onThisDay.years.length > 0) {
            LoveSoftCard() {
              LoveSectionTitle({ text: '那年今日' })
              ForEach(this.buildYears(), (year: OnThisDayYearView) => {
                Column({ space: 6 }) {
                  Text(`${year.year} 年`)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_primary'))
                  ForEach(year.articleTitles, (title: string, index: number) => {
                    Text(`· 文章：${title}`)
                      .fontSize(13)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }, (title: string, index: number) => `article-${index}-${title}`)
                  ForEach(year.albumTitles, (title: string, index: number) => {
                    Text(`· 相册：${title}`)
                      .fontSize(13)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }, (title: string, index: number) => `album-${index}-${title}`)
                  ForEach(year.songTitles, (name: string, index: number) => {
                    Text(`· 歌曲：${name}`)
                      .fontSize(13)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }, (name: string, index: number) => `song-${index}-${name}`)
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ top: 4 })
              }, (year: OnThisDayYearView) => `${year.year}`)
              Text(`共 ${this.onThisDay.totals.articles} 篇文章 · ${this.onThisDay.totals.albums} 个相册 · ${this.onThisDay.totals.songs} 首歌`)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
          }

          Column({ space: 10 }) {
            LoveSectionTitle({ text: '近期纪念日' })
            if (this.dashboard.recent_events.length === 0) {
              LoveSoftCard() {
                Text('还没有纪念日，去「纪念日」页添加你们的第一个重要日子吧。')
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
              }
            } else {
              ForEach(this.buildEvents(), (event: DashboardEventView) => {
                LoveSoftCard() {
                  Row({ space: 8 }) {
                    Column({ space: 4 }) {
                      Row({ space: 6 }) {
                        Text(event.title)
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.love_text'))
                        if (event.important) {
                          Text('★')
                            .fontSize(12)
                            .fontColor($r('app.color.love_peach'))
                        }
                      }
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
