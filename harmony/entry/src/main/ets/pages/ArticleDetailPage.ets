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
  ArticleBlock,
  ArticleDetail,
  CommentCreate,
  CommentNode
} from '../core/Format';
import {
  ArticleDetailParam,
  ArticleEditorParam,
  ArticleVersionsParam
} from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  PageHeader
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

@Entry
@Component
struct ArticleDetailPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State detail: ArticleDetail | null = null;
  @State commentDraft: string = '';
  @State sendingComment: boolean = false;

  private aid: string = '';

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as ArticleDetailParam;
      this.aid = params.aid;
    }
    this.load();
  }

  onPageShow(): void {
    if (this.aid.length > 0) {
      this.load();
    }
  }

  async load(): Promise<void> {
    if (this.detail === null) {
      this.loading = true;
    }
    try {
      this.detail = await AppEnv.getInstance().api.get<ArticleDetail>(`/articles/${this.aid}`);
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private sortedBlocks(detail: ArticleDetail): ArticleBlock[] {
    const blocks = detail.blocks.slice();
    blocks.sort((a: ArticleBlock, b: ArticleBlock): number => a.sort_order - b.sort_order);
    return blocks;
  }

  private openEditor(): void {
    const params: ArticleEditorParam = { aid: this.aid };
    AppNav.push('pages/ArticleEditorPage', params);
  }

  private openVersions(): void {
    const params: ArticleVersionsParam = { aid: this.aid };
    AppNav.push('pages/ArticleVersionsPage', params);
  }

  private remove(): void {
    confirmDialog('删除文章', '删除后可在回收站中恢复，确定删除吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/articles/${this.aid}`);
        DataEvents.emit('articles');
        toast('已删除');
        AppNav.back();
      } catch (deleteError) {
        this.message = ApiError.describe(deleteError as Object);
      }
    });
  }

  private async sendComment(): Promise<void> {
    const draftAtSend = this.commentDraft;
    const text = draftAtSend.trim();
    if (text.length === 0) {
      return;
    }
    this.sendingComment = true;
    try {
      const body: CommentCreate = { content: text };
      await AppEnv.getInstance().api.post<CommentNode>(`/articles/${this.aid}/comments`, body);
      if (this.commentDraft === draftAtSend) {
        this.commentDraft = '';
      }
      await this.load();
      toast('评论已发送');
    } catch (commentError) {
      this.message = ApiError.describe(commentError as Object);
    } finally {
      this.sendingComment = false;
    }
  }

  @Builder
  private headerActions() {
    Row({ space: 10 }) {
      Text('编辑')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_primary'))
        .padding(6)
        .onClick(() => {
          this.openEditor();
        })
      Text('历史')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_primary'))
        .padding(6)
        .onClick(() => {
          this.openVersions();
        })
      Text('删除')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_rose'))
        .padding(6)
        .onClick(() => {
          this.remove();
        })
    }
  }

  @Builder
  private blockView(block: ArticleBlock) {
    if (block.block_type === 'Heading') {
      Text(block.content)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.love_text'))
        .width('100%')
    } else if (block.block_type === 'Quote') {
      Text(block.content)
        .fontSize(15)
        .fontStyle(FontStyle.Italic)
        .fontColor($r('app.color.love_secondary'))
        .width('100%')
        .padding({ left: 12, top: 6, bottom: 6 })
        .border({ width: { left: 3 }, color: $r('app.color.love_lavender') })
    } else if (block.block_type === 'Image') {
      LoveImage({ path: block.content, imageRadius: 12 })
        .width('100%')
        .height(220)
    } else {
      Text(block.content)
        .fontSize(15)
        .lineHeight(24)
        .fontColor($r('app.color.love_text'))
        .width('100%')
    }
  }

  @Builder
  private detailBody() {
    Scroll() {
      Column({ space: 14 }) {
        LoveSuccessBanner({ message: this.message })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.detail === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.load();
            }
          })
        } else if (this.detail !== null) {
          Column({ space: 8 }) {
            Text(this.detail.title)
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.love_text'))
              .width('100%')
            Row({ space: 6 }) {
              LovePill({
                text: this.detail.status === 'Published' ? '已发布' : '草稿',
                tone: this.detail.status === 'Published' ? 'mint' : 'secondary'
              })
              if (this.detail.is_encrypted) {
                LovePill({ text: '加密', icon: 'lock', tone: 'rose' })
              }
              if (this.detail.is_co_created) {
                LovePill({ text: '共同创作', tone: 'lavender' })
              }
              if (this.detail.visibility === 'partners_only') {
                LovePill({ text: '仅彼此', tone: 'peach' })
              }
            }
            Text(`${this.detail.author_nickname} · ${Format.formatDateTime(Format.parseServerDate(this.detail.created_at) ?? Date.now())}`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            if (this.detail.tags.length > 0) {
              Text(this.detail.tags.map((tag: string): string => `#${tag}`).join('  '))
                .fontSize(12)
                .fontColor($r('app.color.love_lavender'))
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          if (this.detail.excerpt !== null && this.detail.excerpt !== undefined && this.detail.excerpt.length > 0) {
            Text(this.detail.excerpt)
              .fontSize(14)
              .fontColor($r('app.color.love_secondary'))
              .width('100%')
              .padding(12)
              .backgroundColor($r('app.color.love_surface'))
              .borderRadius(12)
          }

          LoveSoftCard() {
            Column({ space: 12 }) {
              if (this.sortedBlocks(this.detail).length === 0) {
                Text('（无正文）')
                  .fontSize(14)
                  .fontColor($r('app.color.love_secondary'))
              } else {
                ForEach(this.sortedBlocks(this.detail), (block: ArticleBlock) => {
                  this.blockView(block)
                }, (block: ArticleBlock) => block.bid)
              }
            }
            .width('100%')
          }

          LoveSoftCard() {
            LoveSectionTitle({ text: `评论（${this.detail.comments.length}）` })
            if (this.detail.comments.length === 0) {
              Text('还没有评论，来说点什么吧。')
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
            } else {
              ForEach(this.detail.comments, (comment: CommentNode) => {
                Column({ space: 5 }) {
                  Row({ space: 6 }) {
                    Text(comment.author_nickname)
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                    Text(Format.formatDateTime(Format.parseServerDate(comment.created_at) ?? Date.now()))
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  Text(comment.content)
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                    .width('100%')
                  if (comment.replies.length > 0) {
                    Column({ space: 5 }) {
                      ForEach(comment.replies, (reply: CommentNode) => {
                        Text(`${reply.author_nickname}：${reply.content}`)
                          .fontSize(13)
                          .fontColor($r('app.color.love_text'))
                          .width('100%')
                          .padding(8)
                          .backgroundColor($r('app.color.love_background'))
                          .borderRadius(10)
                      }, (reply: CommentNode) => reply.cid)
                    }
                    .width('100%')
                    .padding({ left: 14 })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ bottom: 6 })
              }, (comment: CommentNode) => comment.cid)
            }
            LoveTextField({
              label: '写评论',
              value: this.commentDraft,
              placeholder: '写下你的评论…',
              multiline: true,
              minHeight: 72,
              onChange: (value: string) => {
                this.commentDraft = value;
              }
            })
            Button(this.sendingComment ? '发送中…' : '发送评论', { type: ButtonType.Capsule })
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor($r('app.color.love_primary'))
              .height(40)
              .width('100%')
              .enabled(!this.sendingComment && this.commentDraft.trim().length > 0)
              .onClick(() => {
                this.sendComment();
              })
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
      PageHeader({ title: '文章详情' }) {
        this.headerActions()
      }
      this.detailBody()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
