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
  Reminder,
  ReminderList,
  ReminderUpsert
} from '../core/Format';
import { Format } from '../core/Format';
import { isoFromLocalDateTime, optionalTrim, timeString, ymdToDate } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { confirmDialog } from '../design/Components';

@Entry
@Component
struct RemindersPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: Reminder[] = [];
  @State activeCount: number = 0;
  @State doneCount: number = 0;
  @State dueCount: number = 0;
  @State includeDone: boolean = false;

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State noteDraft: string = '';
  @State dateDraft: Date = new Date();
  @State hour: number = 9;
  @State minute: number = 0;
  @State audienceIndex: number = 0;
  @State formError: string = '';
  @State saving: boolean = false;
  @State selfUid: string = '';

  private refreshSeq: number = 0;
  private draftSession: number = 0;
  private editingAuthorUid: string = '';

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    const includeDone = this.includeDone;
    if (this.items.length === 0) {
      this.loading = true;
    }
    const query: QueryParam[] = [new QueryParam('limit', '100')];
    if (includeDone) {
      query.push(new QueryParam('include_done', 'true'));
    }
    try {
      const list = await AppEnv.getInstance().api.get<ReminderList>('/cottage/reminders', query);
      if (seq !== this.refreshSeq || includeDone !== this.includeDone) {
        return;
      }
      this.items = list.items;
      this.activeCount = list.active;
      this.doneCount = list.done;
      this.dueCount = list.due;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.refreshSeq || includeDone !== this.includeDone) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.refreshSeq && includeDone === this.includeDone) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private openEditor(reminder: Reminder | null): void {
    this.draftSession += 1;
    this.formError = '';
    this.saving = false;
    if (reminder === null) {
      const target = new Date(Date.now() + 3600 * 1000);
      const parts = Format.parts(target.getTime());
      this.editingId = '';
      this.editingAuthorUid = this.selfUid;
      this.titleDraft = '';
      this.noteDraft = '';
      this.dateDraft = target;
      this.hour = parts.hour;
      this.minute = parts.minute;
      this.audienceIndex = 0;
    } else {
      const ms = Format.parseServerDate(reminder.remind_at) ?? Date.now();
      const parts = Format.parts(ms);
      this.editingId = reminder.rid;
      this.editingAuthorUid = reminder.author_uid;
      this.titleDraft = reminder.title;
      this.noteDraft = reminder.note ?? '';
      this.dateDraft = new Date(parts.year, parts.month - 1, parts.day);
      this.hour = parts.hour;
      this.minute = parts.minute;
      const authorIsSelf = reminder.author_uid === this.selfUid;
      if (reminder.audience === 'both') {
        this.audienceIndex = 0;
      } else if (reminder.audience === 'me') {
        this.audienceIndex = authorIsSelf ? 1 : 2;
      } else if (reminder.audience === 'partner') {
        this.audienceIndex = authorIsSelf ? 2 : 1;
      } else {
        this.audienceIndex = 0;
      }
    }
    this.showEditor = true;
  }

  private audienceValue(): string {
    if (this.audienceIndex === 0) return 'both';
    const authorIsSelf = this.editingAuthorUid === this.selfUid;
    if (this.audienceIndex === 1) {
      return authorIsSelf ? 'me' : 'partner';
    }
    return authorIsSelf ? 'partner' : 'me';
  }

  private selectedTime(): Date {
    return new Date(2000, 0, 1, this.hour, this.minute, 0);
  }

  private async save(): Promise<void> {
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.formError = '请输入提醒标题';
      return;
    }
    const body: ReminderUpsert = {
      title: title,
      note: optionalTrim(this.noteDraft),
      remind_at: isoFromLocalDateTime(this.dateDraft, this.hour, this.minute),
      audience: this.audienceValue()
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<Reminder>(`/cottage/reminders/${editingId}`, body);
        if (session === this.draftSession) {
          this.message = '提醒已更新';
        }
      } else {
        await AppEnv.getInstance().api.post<Reminder>('/cottage/reminders', body);
        if (session === this.draftSession) {
          this.message = '提醒已创建';
        }
      }
      if (session === this.draftSession) {
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('reminders');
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

  private async toggleDone(reminder: Reminder): Promise<void> {
    try {
      const action = reminder.is_done ? 'reopen' : 'done';
      await AppEnv.getInstance().api.post<Reminder>(`/cottage/reminders/${reminder.rid}/${action}`);
      await this.refresh();
      DataEvents.emit('reminders');
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    }
  }

  private remove(reminder: Reminder): void {
    confirmDialog('删除提醒', `确定删除「${reminder.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/reminders/${reminder.rid}`);
        this.message = '提醒已删除';
        await this.refresh();
        DataEvents.emit('reminders');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private audienceLabel(reminder: Reminder): string {
    if (reminder.audience === 'both') return '提醒双方';
    const authorIsSelf = reminder.author_uid === this.selfUid;
    if (reminder.audience === 'me') {
      return authorIsSelf ? '只提醒我' : '只提醒 Ta';
    }
    if (reminder.audience === 'partner') {
      return authorIsSelf ? '提醒 Ta' : '只提醒我';
    }
    return '提醒双方';
  }

  private countdown(reminder: Reminder): string {
    if (reminder.is_done) {
      return reminder.done_by_nickname !== null && reminder.done_by_nickname !== undefined
        ? `${reminder.done_by_nickname} 已完成` : '已完成';
    }
    const target = Format.parseServerDate(reminder.remind_at);
    if (target === null) {
      return '';
    }
    const diff = target - Date.now();
    if (diff <= 0) {
      return '已到期';
    }
    const minutes = Math.floor(diff / 60000);
    if (minutes < 60) {
      return `${Math.max(1, minutes)} 分钟后`;
    }
    const hours = Math.floor(minutes / 60);
    if (hours < 24) {
      return `${hours} 小时后`;
    }
    return `${Math.floor(hours / 24)} 天后`;
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑提醒' : '新建提醒',
      sheetHeight: '92%',
      onClose: () => {
        if (this.saving) {
          return;
        }
        this.draftSession += 1;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '提醒标题',
          value: this.titleDraft,
          placeholder: '例如：周五晚上一起看电影',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '备注（可选）',
          value: this.noteDraft,
          placeholder: '补充说明…',
          multiline: true,
          minHeight: 72,
          onChange: (value: string) => {
            this.noteDraft = value;
          }
        })
        Text('提醒日期')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(2020, 0, 1),
          end: new Date(2100, 11, 31),
          selected: this.dateDraft
        })
          .onDateChange((value: Date) => {
            this.dateDraft = value;
          })
        Text('提醒时间（24 小时制）')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        TimePicker({ selected: this.selectedTime() })
          .useMilitaryTime(true)
          .onChange((value: TimePickerResult) => {
            this.hour = value.hour ?? 0;
            this.minute = value.minute ?? 0;
          })
        Text('提醒对象')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        SegmentTabs({
          labels: ['双方', '只提醒我', '提醒 Ta'],
          selected: this.audienceIndex,
          onSelect: (index: number) => {
            this.audienceIndex = index;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '创建提醒',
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
        Row({ space: 8 }) {
          LovePill({ text: `待办 ${this.activeCount}`, tone: 'primary' })
          LovePill({ text: `到期 ${this.dueCount}`, tone: 'rose' })
          LovePill({ text: `完成 ${this.doneCount}`, tone: 'mint' })
        }
        .width('100%')
        Row() {
          Text('显示已完成')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.includeDone })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              if (isOn === this.includeDone) {
                return;
              }
              this.includeDone = isOn;
              this.items = [];
              this.loading = true;
              this.refresh();
            })
        }
        .width('100%')
        if (this.error.length > 0 && this.items.length > 0) {
          LoveErrorBanner({ message: this.error })
        }
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.items.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.items.length === 0) {
          LoveEmptyState({ icon: 'bell', title: '还没有提醒', message: '为重要的日子设一个提醒吧。' })
        } else {
          ForEach(this.items, (reminder: Reminder) => {
            LoveSoftCard() {
              Row({ space: 10 }) {
                Stack() {
                  AppIcon({
                    name: reminder.is_done ? 'check-circle' : 'circle',
                    iconSize: 22,
                    color: reminder.is_done ? $r('app.color.love_mint') : $r('app.color.love_secondary'),
                    strokeWidth: 1.9
                  })
                }
                .width(30)
                .height(30)
                .accessibilityText('切换提醒完成状态')
                .onClick(() => {
                  this.toggleDone(reminder);
                })
                Column({ space: 4 }) {
                  Row({ space: 6 }) {
                    Text(reminder.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .decoration({
                        type: reminder.is_done ? TextDecorationType.LineThrough : TextDecorationType.None
                      })
                      .layoutWeight(1)
                    if (reminder.is_due && !reminder.is_done) {
                      Column()
                        .width(8)
                        .height(8)
                        .borderRadius(4)
                        .backgroundColor($r('app.color.love_rose'))
                    }
                  }
                  .width('100%')
                  if (reminder.note !== null && reminder.note !== undefined && reminder.note.length > 0) {
                    Text(reminder.note)
                      .fontSize(13)
                      .fontColor($r('app.color.love_secondary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  Row({ space: 6 }) {
                    Text(`${Format.formatDateTime(Format.parseServerDate(reminder.remind_at) ?? Date.now())} · ${this.countdown(reminder)}`)
                      .fontSize(11)
                      .fontColor(reminder.is_due && !reminder.is_done ? $r('app.color.love_rose') : $r('app.color.love_secondary'))
                      .layoutWeight(1)
                    LovePill({ text: this.audienceLabel(reminder), tone: 'lavender' })
                  }
                  .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.openEditor(reminder);
                })
                Text('删除')
                  .fontSize(12)
                  .fontColor($r('app.color.love_rose'))
                  .padding(4)
                  .onClick(() => {
                    this.remove(reminder);
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }
          }, (reminder: Reminder) => reminder.rid)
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
        PageHeader({ title: '提醒' })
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
        title: '新建提醒',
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
