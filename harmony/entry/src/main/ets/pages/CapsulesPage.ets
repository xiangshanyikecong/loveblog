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
import { Format } from '../core/Format';
import {
  Capsule,
  CapsuleCreate
} from '../core/Format';
import { isoFromLocalDateTime } from '../core/Format';
import {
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
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

@Entry
@Component
struct CapsulesPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State capsules: Capsule[] = [];

  @State showEditor: boolean = false;
  @State contentDraft: string = '';
  @State openDate: Date = new Date();
  @State openHour: number = 9;
  @State openMinute: number = 0;
  @State formError: string = '';
  @State saving: boolean = false;

  private editorSession: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.capsules.length === 0) {
      this.loading = true;
    }
    try {
      this.capsules = await AppEnv.getInstance().api.get<Capsule[]>('/capsules');
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private openEditor(): void {
    this.editorSession += 1;
    const target = new Date(Date.now() + 30 * 86400 * 1000);
    this.contentDraft = '';
    this.openDate = target;
    this.openHour = 9;
    this.openMinute = 0;
    this.formError = '';
    this.showEditor = true;
  }

  private async createCapsule(): Promise<void> {
    if (this.saving) {
      return;
    }
    const content = this.contentDraft.trim();
    if (content.length === 0) {
      this.formError = '请写下想对未来说的话';
      return;
    }
    const openAt = new Date(isoFromLocalDateTime(this.openDate, this.openHour, this.openMinute));
    if (openAt.getTime() <= Date.now()) {
      this.formError = '开启时间必须晚于现在';
      return;
    }
    const body: CapsuleCreate = {
      content: content,
      open_at: openAt.toISOString()
    };
    const session = this.editorSession;
    this.saving = true;
    this.formError = '';
    try {
      await AppEnv.getInstance().api.post<Capsule>('/capsules', body);
      if (session === this.editorSession) {
        this.showEditor = false;
      }
      this.message = '时间胶囊已封存';
      await this.refresh();
      DataEvents.emit('capsules');
    } catch (saveError) {
      if (session === this.editorSession) {
        this.formError = ApiError.describe(saveError as Object);
      }
    } finally {
      this.saving = false;
    }
  }

  private remove(capsule: Capsule): void {
    confirmDialog('删除时间胶囊', '删除后无法恢复，确定继续吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/capsules/${capsule.uuid}`);
        this.capsules = this.capsules.filter((item: Capsule): boolean => item.uuid !== capsule.uuid);
        this.message = '已删除';
        DataEvents.emit('capsules');
      } catch (deleteError) {
        this.message = ApiError.describe(deleteError as Object);
      }
    });
  }

  private timeSelected(): Date {
    return new Date(2000, 0, 1, this.openHour, this.openMinute, 0);
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: '新建时间胶囊',
      onClose: () => {
        if (this.saving) {
          return;
        }
        this.editorSession += 1;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '写给未来的话',
          value: this.contentDraft,
          usable: !this.saving,
          placeholder: '到期前内容会被封存，只有到开启时间后才能读取。',
          multiline: true,
          minHeight: 110,
          onChange: (value: string) => {
            if (this.saving) {
              return;
            }
            this.contentDraft = value;
          }
        })
        Text('开启日期')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(),
          end: new Date(2100, 11, 31),
          selected: this.openDate
        })
          .enabled(!this.saving)
          .onDateChange((value: Date) => {
            if (this.saving) {
              return;
            }
            this.openDate = value;
          })
        Text('开启时间（24 小时制）')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        TimePicker({ selected: this.timeSelected() })
          .useMilitaryTime(true)
          .enabled(!this.saving)
          .onChange((value: TimePickerResult) => {
            if (this.saving) {
              return;
            }
            this.openHour = value.hour ?? 0;
            this.openMinute = value.minute ?? 0;
          })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: '封存',
          loading: this.saving,
          usable: !this.saving,
          onTap: () => {
            if (this.saving) {
              return;
            }
            this.createCapsule();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private capsuleCard(capsule: Capsule) {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(capsule.is_open ? '📜' : '🔒')
            .fontSize(22)
          Text(capsule.author_nickname)
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .layoutWeight(1)
          LovePill({
            text: capsule.is_open ? '已开启' : '封存中',
            tone: capsule.is_open ? 'mint' : 'lavender'
          })
        }
        .width('100%')
        if (capsule.is_open) {
          if (capsule.content !== null && capsule.content !== undefined && capsule.content.length > 0) {
            Text(capsule.content)
              .fontSize(15)
              .fontColor($r('app.color.love_text'))
              .width('100%')
          }
        } else {
          Text(`将于 ${Format.formatDateTime(Format.parseServerDate(capsule.open_at) ?? Date.now())} 自动开启`)
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        if (capsule.has_media) {
          Row({ space: 6 }) {
            LovePill({
              text: capsule.media_type === 'video' ? '视频胶囊' : '语音胶囊',
              tone: 'peach'
            })
            if (capsule.is_open && capsule.media_url !== null && capsule.media_url !== undefined) {
              Text('媒体已解锁')
                .fontSize(11)
                .fontColor($r('app.color.love_mint'))
            }
          }
        }
        Row({ space: 8 }) {
          Text(`封存于 ${Format.formatDateTime(Format.parseServerDate(capsule.created_at) ?? Date.now())}`)
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
            .layoutWeight(1)
          Text('删除')
            .fontSize(12)
            .fontColor($r('app.color.love_rose'))
            .onClick(() => {
              this.remove(capsule);
            })
        }
        .width('100%')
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
        } else if (this.error.length > 0 && this.capsules.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.capsules.length === 0) {
          LoveEmptyState({
            icon: '📦',
            title: '还没有时间胶囊',
            message: '写一段话，封存给未来的彼此。'
          })
        } else {
          ForEach(this.capsules, (capsule: Capsule) => {
            this.capsuleCard(capsule)
          }, (capsule: Capsule) => capsule.uuid)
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
        PageHeader({ title: '时间胶囊' })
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

      Button('＋ 新建胶囊', { type: ButtonType.Capsule })
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .height(44)
        .padding({ left: 18, right: 18 })
        .backgroundColor($r('app.color.love_rose'))
        .margin(20)
        .onClick(() => {
          this.openEditor();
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
