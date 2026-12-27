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
import { AppNav } from '../app/SessionStore';
import { ApiError } from '../core/Format';
import {
  AIStatus,
  ArticleBlock,
  ArticleBlockInput,
  ArticleDetail,
  ArticleUpsert,
  PolishRequest,
  PolishResponse
} from '../core/Format';
import { ArticleEditorParam } from '../core/Format';
import { parseTags } from '../core/Format';
import {
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveTextField,
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { toast } from '../design/Components';

@Entry
@Component
struct ArticleEditorPage {
  @State loading: boolean = false;
  @State detailLoaded: boolean = false;
  @State saving: boolean = false;
  @State error: string = '';
  @State titleDraft: string = '';
  @State excerptDraft: string = '';
  @State bodyDraft: string = '';
  @State tagsDraft: string = '';
  @State published: boolean = false;
  @State visibilityIndex: number = 0;

  @State aiSupported: boolean = false;
  @State aiLoading: boolean = false;
  @State aiResult: string = '';
  @State aiError: string = '';

  @State hasConflict: boolean = false;
  @State conflictText: string = '';

  private aid: string = '';
  private version: number = 0;
  private isEncrypted: boolean = false;
  private isCoCreated: boolean = false;
  private partnerCanEdit: boolean = false;
  private hasRichBlocks: boolean = false;
  private existingTags: string[] = [];
  private tagsDirty: boolean = false;
  private originalVisibility: string = '';
  private visibilityDirty: boolean = false;
  private coverUrl: string | null = null;
  private originalBlocks: ArticleBlock[] = [];
  private originalBody: string = '';

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as ArticleEditorParam;
      if (params.aid !== undefined && params.aid.length > 0) {
        this.aid = params.aid;
      }
    }
    if (this.aid.length > 0) {
      this.loadDetail();
    }
    this.loadAiStatus();
  }

  private async loadAiStatus(): Promise<void> {
    try {
      const status = await AppEnv.getInstance().api.get<AIStatus>('/ai/status');
      this.aiSupported = status.enabled && status.features.includes('article_polish');
    } catch (statusError) {
      this.aiSupported = false;
    }
  }

  private async loadDetail(): Promise<void> {
    this.loading = true;
    this.detailLoaded = false;
    this.error = '';
    try {
      const detail = await AppEnv.getInstance().api.get<ArticleDetail>(`/articles/${this.aid}`);
      this.applyDetail(detail);
      this.detailLoaded = true;
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private applyDetail(detail: ArticleDetail): void {
    this.titleDraft = detail.title;
    this.excerptDraft = detail.excerpt ?? '';
    const sorted: ArticleBlock[] = detail.blocks.slice();
    sorted.sort((a: ArticleBlock, b: ArticleBlock): number => a.sort_order - b.sort_order);
    const parts: string[] = [];
    let rich = false;
    for (const block of sorted) {
      parts.push(block.content);
      if (block.block_type !== 'Paragraph') {
        rich = true;
      }
    }
    this.hasRichBlocks = rich;
    this.originalBlocks = sorted.slice();
    this.bodyDraft = parts.join('\n\n');
    this.originalBody = this.bodyDraft;
    this.coverUrl = detail.cover_url ?? null;
    this.existingTags = detail.tags.slice();
    this.tagsDraft = detail.tags.join(', ');
    this.tagsDirty = false;
    this.published = detail.status === 'Published';
    this.originalVisibility = detail.visibility;
    this.visibilityDirty = false;
    if (detail.visibility === 'public') {
      this.visibilityIndex = 0;
    } else if (detail.visibility === 'partners_only') {
      this.visibilityIndex = 1;
    } else {
      this.visibilityIndex = -1;
    }
    this.version = detail.version;
    this.isEncrypted = detail.is_encrypted;
    this.isCoCreated = detail.is_co_created;
    this.partnerCanEdit = detail.partner_can_edit;
  }

  private resolvedVisibility(): string {
    if (!this.visibilityDirty && this.originalVisibility.length > 0) {
      return this.originalVisibility;
    }
    return this.visibilityIndex === 1 ? 'partners_only' : 'public';
  }

  private buildPayload(): ArticleUpsert {
    const blocks: ArticleBlockInput[] = [];
    if (this.aid.length > 0 && this.originalBlocks.length > 0 &&
      this.bodyDraft.trim() === this.originalBody.trim()) {
      for (const block of this.originalBlocks) {
        blocks.push({
          bid: block.bid,
          block_type: block.block_type,
          content: block.content,
          sort_order: block.sort_order
        });
      }
    } else {
      const paragraph: ArticleBlockInput = {
        block_type: 'Paragraph',
        content: this.bodyDraft.trim(),
        sort_order: 0
      };
      if (this.aid.length > 0 && this.originalBlocks.length === 1 &&
        this.originalBlocks[0].block_type === 'Paragraph' && this.originalBlocks[0].bid.length > 0) {
        paragraph.bid = this.originalBlocks[0].bid;
      }
      blocks.push(paragraph);
    }
    const excerpt = this.excerptDraft.trim();
    const payload: ArticleUpsert = {
      title: this.titleDraft.trim(),
      status: this.published ? 'Published' : 'Draft',
      is_encrypted: this.isEncrypted,
      is_co_created: this.isCoCreated,
      partner_can_edit: this.partnerCanEdit,
      visibility: this.resolvedVisibility(),
      cover_url: this.coverUrl,
      tags: this.tagsDirty ? parseTags(this.tagsDraft) : this.existingTags.slice(),
      blocks: blocks
    };
    if (excerpt.length > 0) {
      payload.excerpt = excerpt;
    }
    return payload;
  }

  private async save(forceOverwrite: boolean): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.aid.length > 0 && !this.detailLoaded) {
      this.error = '文章详情尚未加载，请先重试加载';
      return;
    }
    const title = this.titleDraft.trim();
    const body = this.bodyDraft.trim();
    if (title.length === 0) {
      this.error = '请输入文章标题';
      return;
    }
    if (body.length === 0) {
      this.error = '请输入文章正文';
      return;
    }
    if (this.aid.length > 0 && this.hasRichBlocks) {
      this.error = '该文章包含标题、引用或图片等内容块，为避免丢失结构请在 Web 端编辑';
      this.hasConflict = false;
      return;
    }
    this.saving = true;
    this.error = '';
    const payload = this.buildPayload();
    try {
      if (this.aid.length === 0) {
        await AppEnv.getInstance().api.post<ArticleDetail>('/articles', payload);
      } else {
        if (forceOverwrite) {
          const latest = await AppEnv.getInstance().api.get<ArticleDetail>(`/articles/${this.aid}`);
          this.version = latest.version;
        }
        await AppEnv.getInstance().api.put<ArticleDetail>(
          `/articles/${this.aid}`, payload, String(this.version)
        );
      }
      DataEvents.emit('articles');
      toast('已保存');
      AppNav.back();
    } catch (saveError) {
      if (saveError instanceof ApiError && saveError.kind === 'http' && saveError.status === 409) {
        this.hasConflict = true;
        this.conflictText = '这篇文章已被对方更新。你可以载入最新版本，或用当前内容覆盖保存。';
      } else {
        this.error = ApiError.describe(saveError as Object);
      }
    } finally {
      this.saving = false;
    }
  }

  private async runAi(mode: string): Promise<void> {
    if (this.saving || this.aiLoading) {
      return;
    }
    const content = this.bodyDraft.trim();
    if (content.length === 0) {
      this.aiError = '请先输入正文';
      return;
    }
    this.aiLoading = true;
    this.aiError = '';
    this.aiResult = '';
    try {
      const body: PolishRequest = { content: content, mode: mode };
      const response = await AppEnv.getInstance().api.post<PolishResponse>('/ai/article/polish', body);
      this.aiResult = response.text;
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

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSoftCard() {
          Column({ space: 12 }) {
            LoveTextField({
              label: '标题',
              value: this.titleDraft,
              usable: !this.saving,
              placeholder: '文章标题',
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.titleDraft = value;
              }
            })
            LoveTextField({
              label: '摘要（可选）',
              value: this.excerptDraft,
              usable: !this.saving,
              placeholder: '一句话摘要',
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.excerptDraft = value;
              }
            })
            LoveTextField({
              label: '正文',
              value: this.bodyDraft,
              usable: !this.saving,
              placeholder: '写下你们的故事…',
              multiline: true,
              minHeight: 200,
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.bodyDraft = value;
              }
            })
            if (this.aiSupported) {
              LoveSectionTitle({ text: 'AI 辅助' })
              Row({ space: 8 }) {
                Button(this.aiLoading ? '生成中…' : '润色', { type: ButtonType.Capsule })
                  .fontSize(13)
                  .fontColor($r('app.color.love_primary'))
                  .backgroundColor('#1FB44A6F')
                  .height(34)
                  .enabled(!this.aiLoading && !this.saving)
                  .onClick(() => {
                    if (this.saving) {
                      return;
                    }
                    this.runAi('polish');
                  })
                Button('续写', { type: ButtonType.Capsule })
                  .fontSize(13)
                  .fontColor($r('app.color.love_primary'))
                  .backgroundColor('#1FB44A6F')
                  .height(34)
                  .enabled(!this.aiLoading && !this.saving)
                  .onClick(() => {
                    if (this.saving) {
                      return;
                    }
                    this.runAi('continue');
                  })
                Button('校对', { type: ButtonType.Capsule })
                  .fontSize(13)
                  .fontColor($r('app.color.love_primary'))
                  .backgroundColor('#1FB44A6F')
                  .height(34)
                  .enabled(!this.aiLoading && !this.saving)
                  .onClick(() => {
                    if (this.saving) {
                      return;
                    }
                    this.runAi('proofread');
                  })
              }
              if (this.aiLoading) {
                LoveLoadingView({ text: 'AI 正在生成…' })
              }
              if (this.aiResult.length > 0) {
                Column({ space: 8 }) {
                  LoveSectionTitle({ text: 'AI 建议' })
                  Text(this.aiResult)
                    .fontSize(13)
                    .fontColor($r('app.color.love_text'))
                    .width('100%')
                    .maxLines(10)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Row({ space: 8 }) {
                    Button('替换正文', { type: ButtonType.Capsule })
                      .fontSize(12)
                      .fontColor(Color.White)
                      .backgroundColor($r('app.color.love_primary'))
                      .height(34)
                      .layoutWeight(1)
                      .enabled(!this.saving)
                      .onClick(() => {
                        if (this.saving) {
                          return;
                        }
                        this.bodyDraft = this.aiResult;
                        this.aiResult = '';
                      })
                    Button('追加到末尾', { type: ButtonType.Capsule })
                      .fontSize(12)
                      .fontColor($r('app.color.love_primary'))
                      .backgroundColor(Color.Transparent)
                      .border({ width: 1, color: $r('app.color.love_outline') })
                      .height(34)
                      .layoutWeight(1)
                      .enabled(!this.saving)
                      .onClick(() => {
                        if (this.saving) {
                          return;
                        }
                        this.bodyDraft = this.bodyDraft.length === 0 ? this.aiResult : `${this.bodyDraft}\n\n${this.aiResult}`;
                        this.aiResult = '';
                      })
                    Button('取消', { type: ButtonType.Capsule })
                      .fontSize(12)
                      .fontColor($r('app.color.love_secondary'))
                      .backgroundColor(Color.Transparent)
                      .border({ width: 1, color: $r('app.color.love_outline') })
                      .height(34)
                      .enabled(!this.saving)
                      .onClick(() => {
                        if (this.saving) {
                          return;
                        }
                        this.aiResult = '';
                        this.aiError = '';
                      })
                  }
                  .width('100%')
                }
                .width('100%')
                .padding(12)
                .backgroundColor($r('app.color.love_background'))
                .borderRadius(14)
              }
              LoveErrorBanner({ message: this.aiError })
            }
            LoveTextField({
              label: '标签（逗号分隔）',
              value: this.tagsDraft,
              usable: !this.saving,
              placeholder: '旅行, 纪念日',
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.tagsDraft = value;
                this.tagsDirty = true;
              }
            })
            Text('可见范围')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_secondary'))
              .width('100%')
            SegmentTabs({
              labels: ['公开', '仅彼此'],
              selected: this.visibilityIndex,
              onSelect: (index: number) => {
                if (this.saving) {
                  return;
                }
                this.visibilityIndex = index;
                this.visibilityDirty = true;
              }
            })
            if (this.visibilityIndex < 0) {
              Text('当前为其他可见范围，未修改时保存将保持原设置；选择上方选项可更改。')
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
            Row() {
              Text('立即发布')
                .fontSize(15)
                .fontColor($r('app.color.love_text'))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.published })
                .selectedColor($r('app.color.love_primary'))
                .enabled(!this.saving)
                .onChange((isOn: boolean) => {
                  if (this.saving) {
                    return;
                  }
                  this.published = isOn;
                })
            }
            .width('100%')
            LoveErrorBanner({ message: this.error })
            if (this.hasConflict) {
              Column({ space: 8 }) {
                Text(this.conflictText)
                  .fontSize(13)
                  .fontColor($r('app.color.love_rose'))
                  .width('100%')
                Row({ space: 8 }) {
                  LoveSecondaryButton({
                    title: '载入最新',
                    usable: !this.saving,
                    onTap: () => {
                      if (this.saving) {
                        return;
                      }
                      this.hasConflict = false;
                      this.loadDetail();
                    }
                  })
                    .layoutWeight(1)
                  LovePrimaryButton({
                    title: '覆盖保存',
                    loading: this.saving,
                    usable: !this.saving,
                    onTap: () => {
                      if (this.saving) {
                        return;
                      }
                      this.hasConflict = false;
                      this.save(true);
                    }
                  })
                    .layoutWeight(1)
                }
                .width('100%')
              }
              .width('100%')
              .padding(10)
              .backgroundColor('#1FFF5C8A')
              .borderRadius(12)
            }
            LovePrimaryButton({
              title: '保存',
              loading: this.saving,
              usable: !this.saving,
              onTap: () => {
                if (this.saving) {
                  return;
                }
                this.save(false);
              }
            })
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
      PageHeader({ title: this.aid.length > 0 ? '编辑文章' : '写文章' })
      if (this.loading) {
        LoveLoadingView()
      } else if (this.aid.length > 0 && !this.detailLoaded) {
        LoveErrorView({
          message: this.error.length > 0 ? this.error : '加载文章详情失败',
          onRetry: () => {
            this.loadDetail();
          }
        })
      } else {
        this.pageBody()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
