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
import { Event, EventUpsert, Page } from '../core/Format';
import { dateToYmd, ymdToDate } from '../core/Format';
import { Format } from '../core/Format';
import {
  IconBadge,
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
  SegmentTabs,
  TopBar
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

@Component
export struct EventsTab {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State refreshing: boolean = false;
  @State events: Event[] = [];

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State dateDraft: Date = new Date();
  @State isAnniversary: boolean = false;
  @State isImportant: boolean = false;
  @State isYearlyRepeat: boolean = false;
  @State formError: string = '';
  @State saving: boolean = false;

  private dataSub: number = -1;
  private requestSeq: number = 0;
  private editorGeneration: number = 0;
  private visibilityDraft: string = 'PartnersOnly';
  private tagsDraft: string[] = [];

  aboutToAppear(): void {
    this.refresh();
    this.dataSub = DataEvents.on('events', () => {
      this.refresh();
    });
  }

  aboutToDisappear(): void {
    if (this.dataSub !== -1) {
      DataEvents.off(this.dataSub);
      this.dataSub = -1;
    }
  }

  async refresh(): Promise<void> {
    this.requestSeq += 1;
    const seq = this.requestSeq;
    if (this.events.length === 0) {
      this.loading = true;
    }
    try {
      const page = await AppEnv.getInstance().api.get<Page<Event>>('/events');
      if (seq !== this.requestSeq) {
        return;
      }
      this.events = page.items;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.requestSeq) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.requestSeq) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private openEditor(event: Event | null): void {
    if (this.saving || this.loading) {
      return;
    }
    this.formError = '';
    this.editorGeneration += 1;
    if (event === null) {
      this.editingId = '';
      this.titleDraft = '';
      this.dateDraft = new Date();
      this.isAnniversary = false;
      this.isImportant = false;
      this.isYearlyRepeat = false;
      this.visibilityDraft = 'PartnersOnly';
      this.tagsDraft = [];
    } else {
      this.editingId = event.eid;
      this.titleDraft = event.title;
      this.dateDraft = ymdToDate(event.date);
      this.isAnniversary = event.type === 'Anniversary';
      this.isImportant = event.is_important;
      this.isYearlyRepeat = event.is_yearly_repeat;
      this.visibilityDraft = event.visibility;
      this.tagsDraft = event.tags.slice();
    }
    this.showEditor = true;
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    const trimmedTitle = this.titleDraft.trim();
    if (trimmedTitle.length === 0) {
      this.formError = '请输入标题';
      return;
    }
    const body: EventUpsert = {
      title: trimmedTitle,
      date: dateToYmd(this.dateDraft),
      type: this.isAnniversary ? 'Anniversary' : 'Countdown',
      is_important: this.isImportant,
      is_yearly_repeat: this.isYearlyRepeat,
      visibility: this.visibilityDraft,
      tags: this.tagsDraft.slice()
    };
    const generation = this.editorGeneration;
    this.saving = true;
    this.formError = '';
    try {
      if (this.editingId.length > 0) {
        await AppEnv.getInstance().api.put<Event>(`/events/${this.editingId}`, body);
        toast('已保存');
      } else {
        await AppEnv.getInstance().api.post<Event>('/events', body);
        toast('已添加');
      }
      if (generation === this.editorGeneration) {
        this.showEditor = false;
      }
      DataEvents.emit('events');
      await this.refresh();
    } catch (saveError) {
      if (generation === this.editorGeneration) {
        this.formError = ApiError.describe(saveError as Object);
      }
    } finally {
      this.saving = false;
    }
  }

  private remove(event: Event): void {
    confirmDialog('删除纪念日', `确定删除「${event.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/events/${event.eid}`);
        this.events = this.events.filter((item: Event): boolean => item.eid !== event.eid);
        this.message = '已删除';
        DataEvents.emit('events');
      } catch (deleteError) {
        this.message = ApiError.describe(deleteError as Object);
      }
    });
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑纪念日' : '添加纪念日',
      onClose: () => {
        if (this.saving || this.loading) {
          return;
        }
        this.editorGeneration += 1;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '标题',
          value: this.titleDraft,
          placeholder: '例如：在一起的第一天',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        Text('日期')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(1970, 0, 1),
          end: new Date(2100, 11, 31),
          selected: this.dateDraft
        })
          .onDateChange((value: Date) => {
            this.dateDraft = value;
          })
        Text('类型')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        SegmentTabs({
          labels: ['倒计时', '纪念日'],
          selected: this.isAnniversary ? 1 : 0,
          onSelect: (index: number) => {
            this.isAnniversary = index === 1;
          }
        })
        Row() {
          Text('重要纪念日')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.isImportant })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.isImportant = isOn;
            })
        }
        .width('100%')
        Row() {
          Text('每年重复')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.isYearlyRepeat })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.isYearlyRepeat = isOn;
            })
        }
        .width('100%')
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '添加',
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
  private listBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.events.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.events.length === 0) {
          LoveEmptyState({
            icon: 'calendar',
            title: '还没有纪念日',
            message: '记录你们的第一次见面、周年和每一个值得期待的日子。'
          })
        } else {
          ForEach(this.events, (event: Event) => {
            LoveSoftCard() {
              Row({ space: 12 }) {
                IconBadge({
                  name: event.is_important ? 'star' : 'calendar',
                  tone: event.is_important ? 'peach' : 'primary',
                  boxSize: 42,
                  iconSize: 20
                })
                Column({ space: 6 }) {
                  Row({ space: 6 }) {
                    Text(event.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (event.is_important) {
                      AppIcon({ name: 'star', iconSize: 13, color: $r('app.color.love_peach'), strokeWidth: 1.8, filled: true })
                    }
                  }
                  .alignItems(VerticalAlign.Center)
                  Row({ space: 6 }) {
                    AppIcon({ name: 'calendar', iconSize: 12, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
                    Text(event.date)
                      .fontSize(12)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .alignItems(VerticalAlign.Center)
                  LovePill({
                    text: event.type === 'Anniversary' ? '纪念日' : '倒计时',
                    tone: 'lavender'
                  })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.openEditor(event);
                })

                Column({ space: 10 }) {
                  if (event.next_occurrence_days !== null && event.next_occurrence_days !== undefined) {
                    LovePill({
                      text: event.next_occurrence_days === 0 ? '就是今天' : `${event.next_occurrence_days} 天后`,
                      tone: 'primary'
                    })
                  }
                  Stack() {
                    AppIcon({ name: 'trash', iconSize: 15, color: $r('app.color.love_rose'), strokeWidth: 1.9 })
                  }
                  .width(32)
                  .height(32)
                  .borderRadius(16)
                  .backgroundColor($r('app.color.love_surface_muted'))
                  .accessibilityText('删除纪念日')
                  .onClick(() => {
                    this.remove(event);
                  })
                }
                .alignItems(HorizontalAlign.End)
              }
              .alignItems(VerticalAlign.Center)
              .width('100%')
            }
          }, (event: Event) => event.eid)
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
        TopBar({ title: '纪念日' })
        Refresh({ refreshing: $$this.refreshing }) {
          this.listBody()
        }
        .onRefreshing(() => {
          this.refresh();
        })
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')

      LoveFab({
        title: '添加纪念日',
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
