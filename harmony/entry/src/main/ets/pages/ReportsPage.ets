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
import { QueryParam } from '../net/ApiClient';
import {
  AIStatus,
  AnnualMonth,
  AnnualReport,
  MoodCount,
  MonthlyReport,
  MonthlyReportAIRequest,
  MonthlyReportAIResponse,
  ReportHighlight,
  TopSong
} from '../core/Format';
import { Format } from '../core/Format';
import { ymdToDate } from '../core/Format';
import {
  AppIcon,
  moodIconName,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader,
  SegmentTabs
} from '../design/Components';

interface StatItem {
  label: string;
  value: number;
}

@Entry
@Component
struct ReportsPage {
  @State tab: number = 0;
  @State year: number = 0;
  @State month: number = 0;
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State monthly: MonthlyReport | null = null;
  @State annual: AnnualReport | null = null;
  @State aiSupported: boolean = false;
  @State aiLoading: boolean = false;
  @State aiText: string = '';
  @State aiError: string = '';
  @State metricIndex: number = 0;

  private refreshSeq: number = 0;
  private aiSeq: number = 0;
  private aiTextYear: number = 0;
  private aiTextMonth: number = 0;

  aboutToAppear(): void {
    const now = Format.parts(Date.now());
    this.year = now.year;
    this.month = now.month;
    this.loadAiStatus();
    this.refresh();
  }

  private async loadAiStatus(): Promise<void> {
    try {
      const status = await AppEnv.getInstance().api.get<AIStatus>('/ai/status');
      this.aiSupported = status.enabled && status.features.includes('monthly_report');
    } catch (error) {
      this.aiSupported = false;
    }
  }

  private isCurrentRequest(seq: number, tab: number, year: number, month: number): boolean {
    return seq === this.refreshSeq && tab === this.tab &&
      year === this.year && month === this.month;
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    const tab = this.tab;
    const year = this.year;
    const month = this.month;
    if (tab === 0 && this.monthly === null) {
      this.loading = true;
    }
    if (tab === 1 && this.annual === null) {
      this.loading = true;
    }
    try {
      if (tab === 0) {
        const report = await AppEnv.getInstance().api.get<MonthlyReport>('/cottage/reports/monthly', [
          new QueryParam('year', `${year}`),
          new QueryParam('month', `${month}`)
        ]);
        if (!this.isCurrentRequest(seq, tab, year, month)) {
          return;
        }
        this.monthly = report;
      } else {
        const report = await AppEnv.getInstance().api.get<AnnualReport>('/reports/annual', [
          new QueryParam('year', `${year}`)
        ]);
        if (!this.isCurrentRequest(seq, tab, year, month)) {
          return;
        }
        this.annual = report;
      }
      this.error = '';
    } catch (loadError) {
      if (!this.isCurrentRequest(seq, tab, year, month)) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (this.isCurrentRequest(seq, tab, year, month)) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private clearAiNarrative(): void {
    this.aiSeq += 1;
    this.aiTextYear = 0;
    this.aiTextMonth = 0;
    this.aiText = '';
    this.aiError = '';
    this.aiLoading = false;
  }

  private isCurrentAiRequest(seq: number, year: number, month: number): boolean {
    return seq === this.aiSeq && this.tab === 0 && year === this.year && month === this.month;
  }

  private shiftMonth(delta: number): void {
    let month = this.month + delta;
    let year = this.year;
    if (month < 1) {
      month = 12;
      year -= 1;
    } else if (month > 12) {
      month = 1;
      year += 1;
    }
    if (year < 1970 || year > 2100) {
      return;
    }
    this.year = year;
    this.month = month;
    this.monthly = null;
    this.clearAiNarrative();
    this.refresh();
  }

  private shiftYear(delta: number): void {
    const next = this.year + delta;
    if (next < 1970 || next > 2100) {
      return;
    }
    this.year = next;
    this.monthly = null;
    this.annual = null;
    this.clearAiNarrative();
    this.refresh();
  }

  private async generateAiReport(): Promise<void> {
    if (this.aiLoading) {
      return;
    }
    const seq = ++this.aiSeq;
    const year = this.year;
    const month = this.month;
    this.aiLoading = true;
    this.aiError = '';
    this.aiText = '';
    this.aiTextYear = 0;
    this.aiTextMonth = 0;
    try {
      const body: MonthlyReportAIRequest = { year: year, month: month };
      const response = await AppEnv.getInstance().api.post<MonthlyReportAIResponse>('/ai/report/monthly', body);
      if (!this.isCurrentAiRequest(seq, year, month)) {
        return;
      }
      this.aiTextYear = year;
      this.aiTextMonth = month;
      this.aiText = response.text;
    } catch (error) {
      if (!this.isCurrentAiRequest(seq, year, month)) {
        return;
      }
      if (error instanceof ApiError && error.kind === 'http' && error.status === 503) {
        this.aiError = '此实例未启用 AI 月报功能';
      } else {
        this.aiError = ApiError.describe(error as Object);
      }
    } finally {
      if (this.isCurrentAiRequest(seq, year, month)) {
        this.aiLoading = false;
      }
    }
  }

  private monthlyStats(report: MonthlyReport): StatItem[] {
    return [
      { label: '报备', value: report.stats.checkins },
      { label: '心情', value: report.stats.moods },
      { label: '每日一问', value: report.stats.questions },
      { label: '回答', value: report.stats.answers },
      { label: '悄悄话', value: report.stats.chat_messages },
      { label: '新心愿', value: report.stats.wishes_created },
      { label: '完成心愿', value: report.stats.wishes_completed },
      { label: '新计划', value: report.stats.plans_created },
      { label: '完成计划', value: report.stats.plans_completed },
      { label: '新提醒', value: report.stats.reminders_created }
    ];
  }

  private annualStats(report: AnnualReport): StatItem[] {
    return [
      { label: '文章', value: report.stats.articles },
      { label: '相册', value: report.stats.albums },
      { label: '照片', value: report.stats.photos },
      { label: '报备', value: report.stats.checkins },
      { label: '留言', value: report.stats.messages },
      { label: '听歌次数', value: report.stats.songs_played },
      { label: '听歌分钟', value: report.stats.songs_minutes },
      { label: '时间胶囊', value: report.stats.capsules_created },
      { label: '完成心愿', value: report.stats.wishes_completed }
    ];
  }

  private metricValue(month: AnnualMonth): number {
    if (this.metricIndex === 1) return month.songs;
    if (this.metricIndex === 2) return month.checkins;
    return month.articles;
  }

  private maxMetric(report: AnnualReport): number {
    let max = 0;
    for (const month of report.monthly) {
      const value = this.metricValue(month);
      if (value > max) {
        max = value;
      }
    }
    return max;
  }

  private highlightTone(kind: string): string {
    if (kind === 'wish') return 'peach';
    if (kind === 'plan') return 'lavender';
    return 'mint';
  }

  private highlightLabel(kind: string): string {
    if (kind === 'wish') return '心愿';
    if (kind === 'plan') return '计划';
    return '问答';
  }

  @Builder
  private monthlyBody(report: MonthlyReport) {
    LoveSoftCard() {
      Column({ space: 10 }) {
        LoveSectionTitle({ text: `${report.year} 年 ${report.month} 月概览` })
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          ForEach(this.monthlyStats(report), (item: StatItem) => {
            Column({ space: 2 }) {
              Text(`${item.value}`)
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.love_primary'))
              Text(item.label)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('48%')
            .padding({ top: 6, bottom: 6 })
          }, (item: StatItem) => item.label)
        }
        .width('100%')
      }
      .width('100%')
    }

    if (this.aiSupported) {
      LoveSoftCard() {
        Column({ space: 8 }) {
          LoveSectionTitle({ text: 'AI 月报文案' })
          LovePrimaryButton({
            title: this.aiLoading ? '生成中…' : '生成 AI 月报文案',
            icon: 'sparkles',
            loading: this.aiLoading,
            onTap: () => {
              this.generateAiReport();
            }
          })
          LoveErrorBanner({ message: this.aiError })
          if (this.aiText.length > 0 && this.aiTextYear === report.year && this.aiTextMonth === report.month) {
            Text(this.aiText)
              .fontSize(14)
              .lineHeight(22)
              .fontColor($r('app.color.love_text'))
              .width('100%')
              .padding(12)
              .backgroundColor($r('app.color.love_background'))
              .borderRadius(12)
          }
        }
        .width('100%')
      }
    }

    LoveSoftCard() {
      Column({ space: 8 }) {
        LoveSectionTitle({ text: '心情分布' })
        if (report.top_moods.length === 0) {
          Text('这个月还没有心情记录。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        } else {
          ForEach(report.top_moods, (mood: MoodCount) => {
            Row({ space: 8 }) {
              AppIcon({
                name: moodIconName(mood.mood),
                iconSize: 16,
                color: $r('app.color.love_primary'),
                strokeWidth: 1.9
              })
              Text(mood.mood)
                .fontSize(13)
                .fontColor($r('app.color.love_text'))
                .width(86)
              Progress({ value: mood.count, total: Math.max(1, report.top_moods[0].count), type: ProgressType.Linear })
                .color($r('app.color.love_primary'))
                .backgroundColor($r('app.color.love_outline'))
                .layoutWeight(1)
              Text(`${mood.count}`)
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .width(28)
                .textAlign(TextAlign.End)
            }
            .width('100%')
          }, (mood: MoodCount) => mood.mood)
        }
      }
      .width('100%')
    }

    if (report.highlights.length > 0) {
      LoveSoftCard() {
        Column({ space: 8 }) {
          LoveSectionTitle({ text: '本月高光' })
          ForEach(report.highlights, (item: ReportHighlight) => {
            Row({ space: 8 }) {
              LovePill({ text: this.highlightLabel(item.kind), tone: this.highlightTone(item.kind) })
              Column({ space: 2 }) {
                Text(item.title)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.love_text'))
                if (item.subtitle !== null && item.subtitle !== undefined && item.subtitle.length > 0) {
                  Text(item.subtitle)
                    .fontSize(12)
                    .fontColor($r('app.color.love_secondary'))
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
          }, (item: ReportHighlight) => `${item.kind}-${item.title}`)
        }
        .width('100%')
      }
    }
  }

  @Builder
  private annualBody(report: AnnualReport) {
    Column({ space: 10 }) {
      Text(`${report.days_together}`)
        .fontSize(42)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text('在一起的天数')
        .fontSize(14)
        .fontColor('#E6FFFFFF')
      if (report.couple_since !== null && report.couple_since !== undefined) {
        Text(`始于 ${Format.formatDate(ymdToDate(report.couple_since).getTime())}`)
          .fontSize(12)
          .fontColor('#D9FFFFFF')
      }
    }
    .width('100%')
    .padding({ top: 22, bottom: 22 })
    .alignItems(HorizontalAlign.Center)
    .borderRadius(20)
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
    })

    LoveSoftCard() {
      Column({ space: 8 }) {
        LoveSectionTitle({ text: `${report.year} 年度数据` })
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          ForEach(this.annualStats(report), (item: StatItem) => {
            Column({ space: 2 }) {
              Text(`${item.value}`)
                .fontSize(19)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.love_primary'))
              Text(item.label)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('32%')
            .padding({ top: 5, bottom: 5 })
          }, (item: StatItem) => item.label)
        }
        .width('100%')
      }
      .width('100%')
    }

    LoveSoftCard() {
      Column({ space: 8 }) {
        LoveSectionTitle({ text: '全年趋势' })
        SegmentTabs({
          labels: ['文章', '听歌', '打卡'],
          selected: this.metricIndex,
          onSelect: (index: number) => {
            this.metricIndex = index;
          }
        })
        ForEach(report.monthly, (month: AnnualMonth) => {
          Row({ space: 8 }) {
            Text(`${month.month}月`)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
              .width(30)
            Progress({
              value: this.metricValue(month),
              total: Math.max(1, this.maxMetric(report)),
              type: ProgressType.Linear
            })
              .color($r('app.color.love_primary'))
              .backgroundColor($r('app.color.love_outline'))
              .layoutWeight(1)
            Text(`${this.metricValue(month)}`)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
              .width(26)
              .textAlign(TextAlign.End)
          }
          .width('100%')
        }, (month: AnnualMonth) => `${month.month}`)
      }
      .width('100%')
    }

    if (report.top_songs.length > 0) {
      LoveSoftCard() {
        Column({ space: 8 }) {
          LoveSectionTitle({ text: '年度最爱歌曲' })
          ForEach(report.top_songs, (song: TopSong, index: number) => {
            Row({ space: 8 }) {
              Text(`${index + 1}`)
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.love_primary'))
                .width(22)
              Column({ space: 2 }) {
                Text(song.name)
                  .fontSize(14)
                  .fontColor($r('app.color.love_text'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(song.artists !== null && song.artists !== undefined ? song.artists.join(' / ') : '未知歌手')
                  .fontSize(11)
                  .fontColor($r('app.color.love_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text(`${song.play_count} 次`)
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
            }
            .width('100%')
          }, (song: TopSong) => song.song_id)
        }
        .width('100%')
      }
    }

    if (report.highlights.length > 0) {
      LoveSoftCard() {
        Column({ space: 6 }) {
          LoveSectionTitle({ text: '年度高光' })
          ForEach(report.highlights, (text: string, index: number) => {
            Row({ space: 7 }) {
              AppIcon({ name: 'sparkles', iconSize: 14, color: $r('app.color.love_gold'), strokeWidth: 1.9 })
              Text(text)
                .fontSize(13)
                .fontColor($r('app.color.love_text'))
                .layoutWeight(1)
            }
            .alignItems(VerticalAlign.Top)
            .width('100%')
              .width('100%')
          }, (text: string, index: number) => `${index}-${text}`)
        }
        .width('100%')
      }
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.monthly === null && this.annual === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.tab === 0 && this.monthly !== null) {
          this.monthlyBody(this.monthly)
        } else if (this.tab === 1 && this.annual !== null) {
          this.annualBody(this.annual)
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
      PageHeader({ title: '月报与年报' })
      SegmentTabs({
        labels: ['月报', '年报'],
        selected: this.tab,
        onSelect: (index: number) => {
          this.tab = index;
          this.monthly = null;
          this.annual = null;
          this.error = '';
          this.clearAiNarrative();
          this.refresh();
        }
      })
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })
      Row({ space: 14 }) {
        Stack() {
          AppIcon({ name: 'chevron-left', iconSize: 20, color: $r('app.color.love_primary'), strokeWidth: 2.1 })
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .backgroundColor($r('app.color.love_surface'))
        .border({ width: 1, color: $r('app.color.love_outline') })
        .accessibilityText(this.tab === 0 ? '上一个月' : '上一年')
        .onClick(() => {
          if (this.tab === 0) {
            this.shiftMonth(-1);
          } else {
            this.shiftYear(-1);
          }
        })
        Text(this.tab === 0 ? `${this.year} 年 ${this.month} 月` : `${this.year} 年`)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
        Stack() {
          AppIcon({ name: 'chevron-right', iconSize: 20, color: $r('app.color.love_primary'), strokeWidth: 2.1 })
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .backgroundColor($r('app.color.love_surface'))
        .border({ width: 1, color: $r('app.color.love_outline') })
        .accessibilityText(this.tab === 0 ? '下一个月' : '下一年')
        .onClick(() => {
          if (this.tab === 0) {
            this.shiftMonth(1);
          } else {
            this.shiftYear(1);
          }
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ bottom: 4 })
      Refresh({ refreshing: $$this.refreshing }) {
        this.pageBody()
      }
      .onRefreshing(() => {
        this.monthly = null;
        this.annual = null;
        this.refresh();
      })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
