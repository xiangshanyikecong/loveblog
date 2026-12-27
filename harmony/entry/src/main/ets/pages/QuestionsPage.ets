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
import {
  AIStatus,
  DailyQuestion,
  QuestionAnswer,
  QuestionAnswerBody,
  QuestionCreate,
  QuestionsRequest,
  QuestionsResponse,
  TodayQuestion
} from '../core/Format';
import {
  AppIcon,
  IconBadge,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';

@Entry
@Component
struct QuestionsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State question: DailyQuestion | null = null;
  @State promptDraft: string = '';
  @State answerDraft: string = '';
  @State editingAnswer: boolean = false;
  @State saving: boolean = false;

  @State aiSupported: boolean = false;
  @State aiLoading: boolean = false;
  @State aiCandidates: string[] = [];
  @State aiError: string = '';
  @State showAiSheet: boolean = false;

  private refreshSeq: number = 0;

  aboutToAppear(): void {
    this.refresh();
    this.loadAiStatus();
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    if (this.question === null) {
      this.loading = true;
    }
    try {
      const today = await AppEnv.getInstance().api.get<TodayQuestion>('/cottage/questions/today');
      if (seq !== this.refreshSeq) {
        return;
      }
      this.question = today.item !== undefined ? today.item : null;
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

  private async loadAiStatus(): Promise<void> {
    try {
      const status = await AppEnv.getInstance().api.get<AIStatus>('/ai/status');
      this.aiSupported = status.enabled && status.features.includes('question_generate');
    } catch (statusError) {
      this.aiSupported = false;
    }
  }

  private async createQuestion(): Promise<void> {
    const prompt = this.promptDraft.trim();
    if (prompt.length === 0) {
      this.message = '请输入今日问题';
      return;
    }
    this.saving = true;
    try {
      const body: QuestionCreate = { prompt: prompt };
      await AppEnv.getInstance().api.post<DailyQuestion>('/cottage/questions', body);
      this.message = '今日问题已创建';
      this.promptDraft = '';
      await this.refresh();
      DataEvents.emit('questions');
    } catch (createError) {
      this.message = ApiError.describe(createError as Object);
    } finally {
      this.saving = false;
    }
  }

  private async answerQuestion(): Promise<void> {
    if (this.question === null) {
      return;
    }
    const content = this.answerDraft.trim();
    if (content.length === 0) {
      this.message = '请输入你的回答';
      return;
    }
    this.saving = true;
    try {
      const body: QuestionAnswerBody = { content: content };
      await AppEnv.getInstance().api.post<DailyQuestion>(`/cottage/questions/${this.question.qid}/answer`, body);
      this.message = '回答已保存';
      this.answerDraft = '';
      this.editingAnswer = false;
      await this.refresh();
      DataEvents.emit('questions');
    } catch (answerError) {
      this.message = ApiError.describe(answerError as Object);
    } finally {
      this.saving = false;
    }
  }

  private async generateAi(): Promise<void> {
    if (this.aiLoading) {
      return;
    }
    this.aiLoading = true;
    this.aiError = '';
    try {
      const body: QuestionsRequest = { count: 3 };
      const response = await AppEnv.getInstance().api.post<QuestionsResponse>('/ai/questions/generate', body);
      this.aiCandidates = response.questions;
      this.showAiSheet = true;
    } catch (aiFailure) {
      if (aiFailure instanceof ApiError && aiFailure.kind === 'http' && aiFailure.status === 503) {
        this.aiError = '此实例未启用 AI 辅助功能';
      } else {
        this.aiError = ApiError.describe(aiFailure as Object);
      }
    } finally {
      this.aiLoading = false;
    }
  }

  private myAnswer(q: DailyQuestion): QuestionAnswer | null {
    for (const answer of q.answers) {
      if (answer.is_self) {
        return answer;
      }
    }
    return null;
  }

  private partnerAnswer(q: DailyQuestion): QuestionAnswer | null {
    for (const answer of q.answers) {
      if (!answer.is_self) {
        return answer;
      }
    }
    return null;
  }

  private mineAnswered(q: DailyQuestion): boolean {
    const answer = this.myAnswer(q);
    return answer !== null && answer.answered;
  }

  private mineVisibleContent(q: DailyQuestion): string {
    const answer = this.myAnswer(q);
    if (answer === null || !answer.answered || answer.content === null || answer.content === undefined) {
      return '';
    }
    return answer.content;
  }

  private partnerAnswered(q: DailyQuestion): boolean {
    const answer = this.partnerAnswer(q);
    return answer !== null && answer.answered;
  }

  private partnerVisibleContent(q: DailyQuestion): string {
    const answer = this.partnerAnswer(q);
    if (answer === null || !q.revealed || !answer.content_visible ||
      answer.content === null || answer.content === undefined) {
      return '';
    }
    return answer.content;
  }

  @Builder
  private aiSheet() {
    ModalSheet({
      title: 'AI 出题候选',
      onClose: () => {
        this.showAiSheet = false;
      }
    }) {
      Column({ space: 10 }) {
        Text('选择一个候选题目，会填入创建输入框，不会自动创建。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        if (this.aiCandidates.length === 0) {
          Text('AI 没有返回候选题目。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        } else {
          ForEach(this.aiCandidates, (candidate: string, index: number) => {
            Column() {
              LoveSoftCard() {
                Row({ space: 6 }) {
                  AppIcon({ name: 'sparkles', iconSize: 15, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
                  Text(candidate)
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                    .layoutWeight(1)
                }
                .alignItems(VerticalAlign.Top)
                .width('100%')
                  .width('100%')
              }
            }
            .width('100%')
            .onClick(() => {
              this.promptDraft = candidate;
              this.showAiSheet = false;
            })
          }, (candidate: string, index: number) => `${index}-${candidate}`)
        }
      }
      .width('100%')
    }
  }

  @Builder
  private createCard() {
    LoveSoftCard() {
      Column({ space: 12 }) {
        IconBadge({ name: 'mail', tone: 'lavender', boxSize: 60, iconSize: 30 })
        Text('今天还没有问题')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
        Text('写一个想问对方的问题，两人盲答后一起揭晓。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .textAlign(TextAlign.Center)
        LoveTextField({
          label: '今日问题',
          value: this.promptDraft,
          placeholder: '例如：最近哪一刻让你觉得被爱？',
          multiline: true,
          minHeight: 72,
          onChange: (value: string) => {
            this.promptDraft = value;
          }
        })
        LovePrimaryButton({
          title: '创建今日问题',
          loading: this.saving,
          onTap: () => {
            this.createQuestion();
          }
        })
        if (this.aiSupported) {
          LoveSecondaryButton({
            title: this.aiLoading ? 'AI 出题中…' : 'AI 出题',
            icon: 'sparkles',
            loading: this.aiLoading,
            onTap: () => {
              this.generateAi();
            }
          })
          LoveErrorBanner({ message: this.aiError })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
  }

  @Builder
  private questionCard(q: DailyQuestion) {
    LoveSoftCard() {
      Column({ space: 10 }) {
        Row({ space: 6 }) {
          LovePill({ text: q.question_date, tone: 'lavender' })
          if (q.revealed) {
            LovePill({ text: '已揭晓', tone: 'mint' })
          }
        }
        Text(q.prompt)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_text'))
          .width('100%')
        Text(`由 ${q.author_nickname} 出题`)
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')

        Divider().color($r('app.color.love_outline'))

        Column({ space: 5 }) {
          LoveSectionTitle({ text: '我的回答' })
          if (this.mineVisibleContent(q).length > 0) {
            Text(this.mineVisibleContent(q))
              .fontSize(14)
              .fontColor($r('app.color.love_text'))
              .width('100%')
          } else {
            Text('还没有回答')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(12)
        .backgroundColor($r('app.color.love_background'))
        .borderRadius(14)

        Column({ space: 5 }) {
          LoveSectionTitle({ text: 'Ta 的回答' })
          if (this.partnerAnswered(q)) {
            if (this.partnerVisibleContent(q).length > 0) {
              Text(this.partnerVisibleContent(q))
                .fontSize(14)
                .fontColor($r('app.color.love_text'))
                .width('100%')
            } else {
              Row({ space: 6 }) {
                AppIcon({ name: 'lock', iconSize: 14, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
                Text('双方都回答后揭晓')
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
              }
              .alignItems(VerticalAlign.Center)
            }
          } else {
            Text('对方还没有回答')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(12)
        .backgroundColor($r('app.color.love_background'))
        .borderRadius(14)

        if (!this.mineAnswered(q)) {
          LoveTextField({
            label: '我的回答',
            value: this.answerDraft,
            placeholder: '写下你的回答…',
            multiline: true,
            minHeight: 84,
            onChange: (value: string) => {
              this.answerDraft = value;
            }
          })
          LovePrimaryButton({
            title: '提交回答',
            loading: this.saving,
            onTap: () => {
              this.answerQuestion();
            }
          })
        } else if (!q.revealed) {
          if (!this.editingAnswer) {
            LoveSecondaryButton({
              title: '修改我的回答',
              onTap: () => {
                const mine = this.myAnswer(q);
                this.answerDraft = mine !== null ? (mine.content ?? '') : '';
                this.editingAnswer = true;
              }
            })
          } else {
            Text('揭晓前可以修改回答')
              .fontSize(12)
              .fontColor($r('app.color.love_primary'))
              .width('100%')
            LoveTextField({
              label: '我的回答',
              value: this.answerDraft,
              placeholder: '修改你的回答…',
              multiline: true,
              minHeight: 84,
              onChange: (value: string) => {
                this.answerDraft = value;
              }
            })
            Row({ space: 10 }) {
              Text('取消')
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
                .onClick(() => {
                  this.editingAnswer = false;
                  this.answerDraft = '';
                })
              LovePrimaryButton({
                title: '更新回答',
                loading: this.saving,
                onTap: () => {
                  this.answerQuestion();
                }
              })
                .layoutWeight(1)
            }
            .width('100%')
          }
        }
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
        } else if (this.error.length > 0 && this.question === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.question === null) {
          this.createCard()
        } else {
          this.questionCard(this.question)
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
    Stack() {
      Column() {
        PageHeader({ title: '每日一问' })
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

      if (this.showAiSheet) {
        this.aiSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
