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
import { ACTION_MOOD_UPSERT, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { Ids } from '../core/ChatCrypto';
import {
  Mood,
  MoodCalendar,
  MoodCreate,
  TodayMoods
} from '../core/Format';
import { Format } from '../core/Format';
import { optionalTrim } from '../core/Format';
import {
  AppIcon,
  IconBadge,
  moodIconName,
  moodTone,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  PageHeader
} from '../design/Components';

interface MoodOption {
  mood: string;
  emoji: string;
  label: string;
}

const MOOD_OPTIONS: MoodOption[] = [
  { mood: '开心', emoji: '😄', label: '开心' },
  { mood: '幸福', emoji: '🥰', label: '幸福' },
  { mood: '平静', emoji: '😌', label: '平静' },
  { mood: '想你', emoji: '🥺', label: '想你' },
  { mood: '难过', emoji: '😢', label: '难过' },
  { mood: '生气', emoji: '😠', label: '生气' }
];

@Entry
@Component
struct MoodPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State today: TodayMoods | null = null;
  @State calendarItems: Mood[] = [];
  @State selectedMood: number = 0;
  @State noteDraft: string = '';
  @State saving: boolean = false;
  @State savingFailed: boolean = false;

  private outboxSub: number = -1;

  aboutToAppear(): void {
    this.refresh();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_MOOD_UPSERT)) {
        this.refresh();
      }
    });
  }

  aboutToDisappear(): void {
    if (this.outboxSub !== -1) {
      OutboxEvents.unsubscribe(this.outboxSub);
      this.outboxSub = -1;
    }
  }

  async refresh(): Promise<void> {
    if (this.today === null) {
      this.loading = true;
    }
    try {
      const nowMs = Date.now();
      const todayYmd = Format.todayString(nowMs);
      const now = Format.parts(nowMs);
      const todayData = await AppEnv.getInstance().api.get<TodayMoods>('/cottage/mood/today', [
        new QueryParam('on', todayYmd)
      ]);
      const calendar = await AppEnv.getInstance().api.get<MoodCalendar>('/cottage/mood/calendar', [
        new QueryParam('year', `${now.year}`),
        new QueryParam('month', `${now.month}`)
      ]);
      this.today = todayData;
      const sorted = calendar.items.slice();
      sorted.sort((a: Mood, b: Mood): number => a.mood_date < b.mood_date ? 1 : (a.mood_date > b.mood_date ? -1 : 0));
      this.calendarItems = sorted;
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private async checkIn(): Promise<void> {
    if (this.saving) {
      return;
    }
    const option = MOOD_OPTIONS[this.selectedMood];
    const noteAtSubmit = this.noteDraft;
    const nowMs = Date.now();
    const body: MoodCreate = {
      mood: option.mood,
      emoji: option.emoji,
      note: optionalTrim(noteAtSubmit),
      mood_date: Format.todayString(nowMs)
    };
    const key = Ids.next();
    const payload = JSON.stringify(body);
    const outbox = AppEnv.getInstance().outbox;
    const scope = outbox.captureScope();
    this.saving = true;
    this.savingFailed = false;
    try {
      if (outbox.hasPending(ACTION_MOOD_UPSERT, payload)) {
        if (await outbox.enqueue(ACTION_MOOD_UPSERT, payload, key, scope)) {
          this.message = '心情更新已加入同步队列，将按顺序自动同步';
          if (this.noteDraft === noteAtSubmit) {
            this.noteDraft = '';
          }
        } else {
          this.message = '离线暂存失败，心情未保存，请稍后重试';
          this.savingFailed = true;
        }
        return;
      }
      try {
        await AppEnv.getInstance().api.post<Mood>('/cottage/mood', body, key);
        this.message = '今天的心情已记录';
        if (this.noteDraft === noteAtSubmit) {
          this.noteDraft = '';
        }
        await this.refresh();
      } catch (saveError) {
        if (saveError instanceof ApiError && saveError.isTransport) {
          if (await outbox.enqueue(ACTION_MOOD_UPSERT, payload, key, scope)) {
            this.message = '已离线暂存，将在恢复网络后自动同步';
            if (this.noteDraft === noteAtSubmit) {
              this.noteDraft = '';
            }
          } else {
            this.message = '离线暂存失败，心情未保存，请稍后重试';
            this.savingFailed = true;
          }
        } else {
          this.message = ApiError.describe(saveError as Object);
          this.savingFailed = true;
        }
      }
    } finally {
      this.saving = false;
    }
  }

  private moodLine(mood: Mood | null | undefined, emptyText: string): string {
    if (mood === null || mood === undefined) {
      return emptyText;
    }
    const note = mood.note !== null && mood.note !== undefined && mood.note.length > 0 ? ` · ${mood.note}` : '';
    return `${mood.mood}${note}`;
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 14 }) {
        LoveSuccessBanner({ message: this.message })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.today === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else {
          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '今天的心情' })
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
                ForEach(MOOD_OPTIONS, (option: MoodOption, index: number) => {
                  Row({ space: 5 }) {
                    AppIcon({
                      name: moodIconName(option.mood),
                      iconSize: 16,
                      color: index === this.selectedMood ? $r('app.color.love_primary') : $r('app.color.love_secondary'),
                      strokeWidth: 1.9
                    })
                    Text(option.label)
                      .fontSize(13)
                      .fontWeight(index === this.selectedMood ? FontWeight.Medium : FontWeight.Regular)
                      .fontColor(index === this.selectedMood ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
                  }
                  .alignItems(VerticalAlign.Center)
                  .justifyContent(FlexAlign.Center)
                  .width('32%')
                  .padding({ top: 9, bottom: 9 })
                  .margin({ bottom: 8 })
                  .backgroundColor(index === this.selectedMood ? '#1FB44A6F' : $r('app.color.love_background'))
                  .border({ width: 1, color: index === this.selectedMood ? $r('app.color.love_primary') : $r('app.color.love_outline') })
                  .borderRadius(18)
                  .onClick(() => {
                    this.selectedMood = index;
                  })
                }, (option: MoodOption) => option.mood)
              }
              .width('100%')
              LoveTextField({
                label: '想说的话（可选）',
                value: this.noteDraft,
                placeholder: '记录此刻的心情…',
                multiline: true,
                minHeight: 72,
                onChange: (value: string) => {
                  this.noteDraft = value;
                }
              })
              LovePrimaryButton({
                title: '记录今天的心情',
                loading: this.saving,
                onTap: () => {
                  this.checkIn();
                }
              })
            }
            .width('100%')
          }

          if (this.today !== null) {
            LoveSoftCard() {
              Column({ space: 10 }) {
                LoveSectionTitle({ text: '今天的我们' })
                Row({ space: 6 }) {
                  Text('我：')
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                  if (this.today.mine !== null && this.today.mine !== undefined) {
                    AppIcon({ name: moodIconName(this.today.mine.mood), iconSize: 16, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
                  }
                  Text(this.moodLine(this.today.mine, '还没有记录'))
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                    .layoutWeight(1)
                }
                .alignItems(VerticalAlign.Center)
                .width('100%')
                Divider().color($r('app.color.love_outline'))
                Row({ space: 6 }) {
                  Text('Ta：')
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                  if (this.today.partner !== null && this.today.partner !== undefined) {
                    AppIcon({ name: moodIconName(this.today.partner.mood), iconSize: 16, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
                  }
                  Text(this.moodLine(this.today.partner, '还没有记录'))
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                    .layoutWeight(1)
                }
                .alignItems(VerticalAlign.Center)
                .width('100%')
              }
              .width('100%')
            }
          }

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '心情日历' })
              if (this.calendarItems.length === 0) {
                Text('这个月还没有心情记录。')
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
              } else {
                ForEach(this.calendarItems, (mood: Mood) => {
                  Row({ space: 8 }) {
                    IconBadge({
                      name: moodIconName(mood.mood),
                      tone: moodTone(mood.mood),
                      boxSize: 36,
                      iconSize: 18
                    })
                    Column({ space: 2 }) {
                      Text(`${mood.mood} · ${mood.author_nickname}`)
                        .fontSize(13)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_text'))
                      if (mood.note !== null && mood.note !== undefined && mood.note.length > 0) {
                        Text(mood.note)
                          .fontSize(12)
                          .fontColor($r('app.color.love_secondary'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text(mood.mood_date)
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .width('100%')
                  .padding({ top: 5, bottom: 5 })
                }, (mood: Mood) => mood.mid)
              }
            }
            .width('100%')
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
      PageHeader({ title: '心情打卡' })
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
