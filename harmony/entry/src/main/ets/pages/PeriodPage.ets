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
import { DataEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import {
  Period,
  PeriodList,
  PeriodSummary,
  PeriodUpsert
} from '../core/Format';
import { Format } from '../core/Format';
import { dateToYmd, optionalTrim, ymdToDate } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

class CalendarCell {
  key: string = '';
  label: string = '';
  empty: boolean = true;
  isToday: boolean = false;
  isPeriod: boolean = false;
  isPredicted: boolean = false;
}

@Entry
@Component
struct PeriodPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: Period[] = [];
  @State summary: PeriodSummary | null = null;
  @State selfUid: string = '';

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State startDate: Date = new Date();
  @State endEnabled: boolean = false;
  @State endDate: Date = new Date();
  @State noteDraft: string = '';
  @State formError: string = '';
  @State saving: boolean = false;

  private draftSession: number = 0;
  private refreshSeq: number = 0;

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const list = await AppEnv.getInstance().api.get<PeriodList>(
        '/cottage/period', [new QueryParam('limit', '60')]
      );
      const summary = await AppEnv.getInstance().api.get<PeriodSummary>('/cottage/period/summary');
      if (seq !== this.refreshSeq) {
        return;
      }
      this.items = list.items;
      this.summary = summary;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.refreshSeq) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.refreshSeq) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private openEditor(period: Period | null): void {
    this.draftSession += 1;
    this.formError = '';
    this.saving = false;
    if (period === null) {
      this.editingId = '';
      this.startDate = ymdToDate(Format.todayString());
      this.endEnabled = false;
      this.endDate = this.startDate;
      this.noteDraft = '';
    } else {
      this.editingId = period.pcid;
      this.startDate = ymdToDate(period.start_date);
      if (period.end_date !== null && period.end_date !== undefined && period.end_date.length > 0) {
        this.endEnabled = true;
        this.endDate = ymdToDate(period.end_date);
      } else {
        this.endEnabled = false;
        this.endDate = ymdToDate(period.start_date);
      }
      this.noteDraft = period.note ?? '';
    }
    this.showEditor = true;
  }

  private async save(): Promise<void> {
    const startYmd = dateToYmd(this.startDate);
    let endYmd: string | null = null;
    if (this.endEnabled) {
      endYmd = dateToYmd(this.endDate);
      if (endYmd < startYmd) {
        this.formError = '结束日期不能早于开始日期';
        return;
      }
    }
    const body: PeriodUpsert = {
      start_date: startYmd,
      end_date: endYmd,
      note: optionalTrim(this.noteDraft)
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<Period>(`/cottage/period/${editingId}`, body);
      } else {
        await AppEnv.getInstance().api.post<Period>('/cottage/period', body);
      }
      if (session === this.draftSession) {
        this.message = editingId.length > 0 ? '记录已更新' : '记录已添加';
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('period');
    } catch (saveError) {
      if (session === this.draftSession) {
        this.formError = ApiError.describe(saveError as Object);
      }
    } finally {
      if (session === this.draftSession) {
        this.saving = false;
      }
    }
  }

  private remove(period: Period): void {
    confirmDialog('删除记录', '确定删除这条生理期记录吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/period/${period.pcid}`);
        this.message = '记录已删除';
        await this.refresh();
        DataEvents.emit('period');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private phaseIcon(phase: string): string {
    if (phase === 'in_period') return 'flower';
    if (phase === 'due_soon') return 'alarm';
    if (phase === 'overdue') return 'hourglass';
    if (phase === 'normal') return 'leaf';
    return 'calendar';
  }

  private phaseColor(phase: string): ResourceColor {
    if (phase === 'in_period') return $r('app.color.love_rose');
    if (phase === 'due_soon') return $r('app.color.love_peach');
    if (phase === 'overdue') return $r('app.color.love_primary');
    if (phase === 'normal') return $r('app.color.love_mint');
    return $r('app.color.love_secondary');
  }

  private phaseTitle(phase: string): string {
    if (phase === 'in_period') return '经期中';
    if (phase === 'due_soon') return '即将到来';
    if (phase === 'overdue') return '预计日期已过';
    if (phase === 'normal') return '周期正常';
    return '暂无记录';
  }

  private predictedLine(summary: PeriodSummary): string {
    if (summary.predicted_next_start === null || summary.predicted_next_start === undefined) {
      return '记录至少一次后可预测下次日期';
    }
    let detail = `预计下次：${summary.predicted_next_start}`;
    if (summary.predicted_days_until !== null && summary.predicted_days_until !== undefined) {
      if (summary.predicted_days_until > 0) {
        detail += ` · 还有 ${summary.predicted_days_until} 天`;
      } else if (summary.predicted_days_until === 0) {
        detail += ' · 就是今天';
      } else {
        detail += ` · 已过去 ${-summary.predicted_days_until} 天`;
      }
    }
    return detail;
  }

  private periodEndMs(period: Period, todayStart: number): number {
    if (period.end_date !== null && period.end_date !== undefined && period.end_date.length > 0) {
      return ymdToDate(period.end_date).getTime();
    }
    return todayStart;
  }

  private buildCalendar(): CalendarCell[] {
    const nowMs = Date.now();
    const now = Format.parts(nowMs);
    const firstWeekday = Format.firstWeekday(now.year, now.month);
    const days = Format.daysInMonth(now.year, now.month);
    const todayStart = Format.startOfDay(nowMs);
    let predictedDayMs = -1;
    if (this.summary !== null && this.summary.predicted_next_start !== null &&
      this.summary.predicted_next_start !== undefined) {
      predictedDayMs = ymdToDate(this.summary.predicted_next_start).getTime();
    }
    const cells: CalendarCell[] = [];
    for (let i = 0; i < firstWeekday; i++) {
      const blank = new CalendarCell();
      blank.key = `blank-${i}`;
      cells.push(blank);
    }
    for (let day = 1; day <= days; day++) {
      const cell = new CalendarCell();
      const dayMs = new Date(now.year, now.month - 1, day).getTime();
      cell.key = `day-${day}`;
      cell.label = `${day}`;
      cell.empty = false;
      cell.isToday = dayMs === todayStart;
      cell.isPredicted = predictedDayMs >= 0 && predictedDayMs === dayMs;
      for (const period of this.items) {
        const start = ymdToDate(period.start_date).getTime();
        const end = this.periodEndMs(period, todayStart);
        if (dayMs >= start && dayMs <= end) {
          cell.isPeriod = true;
          break;
        }
      }
      cells.push(cell);
    }
    return cells;
  }

  @Builder
  private calendarCard() {
    LoveSoftCard() {
      Column({ space: 8 }) {
        LoveSectionTitle({ text: '本月日历' })
        Row() {
          ForEach(['日', '一', '二', '三', '四', '五', '六'], (label: string) => {
            Text(label)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
              .width('14.28%')
              .textAlign(TextAlign.Center)
          }, (label: string) => label)
        }
        .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.buildCalendar(), (cell: CalendarCell) => {
            Column() {
              if (!cell.empty) {
                Text(cell.label)
                  .fontSize(12)
                  .fontWeight(cell.isToday || cell.isPeriod ? FontWeight.Medium : FontWeight.Regular)
                  .fontColor(cell.isPeriod ? $r('app.color.love_rose') : (cell.isPredicted ? $r('app.color.love_lavender') : $r('app.color.love_text')))
              }
            }
            .width('14.28%')
            .height(34)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(cell.isPeriod ? '#33FF5C8A' : (cell.isPredicted ? '#339B87F5' : Color.Transparent))
            .borderRadius(10)
            .border({ width: cell.isToday ? 1 : 0, color: $r('app.color.love_primary') })
          }, (cell: CalendarCell) => cell.key)
        }
        .width('100%')
        Row({ space: 12 }) {
          Text('● 经期')
            .fontSize(11)
            .fontColor($r('app.color.love_rose'))
          Text('● 预测')
            .fontSize(11)
            .fontColor($r('app.color.love_lavender'))
          Text('◯ 今天')
            .fontSize(11)
            .fontColor($r('app.color.love_primary'))
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑记录' : '新增记录',
      sheetHeight: '90%',
      onClose: () => {
        if (this.saving) {
          return;
        }
        this.draftSession += 1;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('开始日期')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(2015, 0, 1),
          end: new Date(2050, 11, 31),
          selected: this.startDate
        })
          .onDateChange((value: Date) => {
            this.startDate = value;
          })
        Row() {
          Text('记录结束日期')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.endEnabled })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.endEnabled = isOn;
            })
        }
        .width('100%')
        if (this.endEnabled) {
          DatePicker({
            start: new Date(2015, 0, 1),
            end: new Date(2050, 11, 31),
            selected: this.endDate
          })
            .onDateChange((value: Date) => {
            this.endDate = value;
          })
        }
        LoveTextField({
          label: '备注（可选）',
          value: this.noteDraft,
          placeholder: '记录身体感受…',
          multiline: true,
          minHeight: 80,
          onChange: (value: string) => {
            this.noteDraft = value;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '添加记录',
          loading: this.saving,
          onTap: () => {
            this.save();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.summary === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.summary !== null) {
          LoveSoftCard() {
            Column({ space: 6 }) {
              Row({ space: 7 }) {
                AppIcon({
                  name: this.phaseIcon(this.summary.phase),
                  iconSize: 18,
                  color: this.phaseColor(this.summary.phase),
                  strokeWidth: 1.9
                })
                Text(this.phaseTitle(this.summary.phase))
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.love_text'))
              }
              .alignItems(VerticalAlign.Center)
              .width('100%')
              Text(this.predictedLine(this.summary))
                .fontSize(13)
                .fontColor($r('app.color.love_primary'))
                .width('100%')
              Text(`平均周期 ${this.summary.avg_cycle_days ?? '—'} 天 · 平均经期 ${this.summary.avg_period_days ?? '—'} 天 · 已记录 ${this.summary.cycle_count} 次`)
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
            .width('100%')
          }
          this.calendarCard()

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '历史记录' })
              if (this.items.length === 0) {
                Text('还没有记录，点击右下角开始记录。')
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
              } else {
                ForEach(this.items, (period: Period) => {
                  Row({ space: 8 }) {
                    Column({ space: 3 }) {
                      Text(period.end_date !== null && period.end_date !== undefined
                        ? `${period.start_date} ~ ${period.end_date}` : `${period.start_date} · 进行中`)
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_text'))
                      if (period.note !== null && period.note !== undefined && period.note.length > 0) {
                        Text(period.note)
                          .fontSize(12)
                          .fontColor($r('app.color.love_secondary'))
                      }
                      Text(`记录人：${period.author_nickname}`)
                        .fontSize(11)
                        .fontColor($r('app.color.love_secondary'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    .onClick(() => {
                      if (period.author_uid === this.selfUid) {
                        this.openEditor(period);
                      }
                    })
                    if (period.length_days !== null && period.length_days !== undefined) {
                      LovePill({ text: `${period.length_days} 天`, tone: 'rose' })
                    }
                    if (period.author_uid === this.selfUid) {
                      Text('删除')
                        .fontSize(12)
                        .fontColor($r('app.color.love_rose'))
                        .padding(4)
                        .onClick(() => {
                          this.remove(period);
                        })
                    }
                  }
                  .width('100%')
                  .padding({ top: 5, bottom: 5 })
                }, (period: Period) => period.pcid)
              }
            }
            .width('100%')
          }
        }
        Column().height(76)
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        PageHeader({ title: '生理期关怀' })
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

      LoveFab({
        title: '记录',
        onTap: () => {
          this.openEditor(null);
          }
      })

      if (this.showEditor) {
        this.editorSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
