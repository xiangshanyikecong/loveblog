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
  AlbumDetail,
  AlbumMedia,
  CommentCreate,
  CommentNode
} from '../core/Format';
import { AlbumDetailParam, AlbumEditorParam } from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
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
struct AlbumDetailPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State detail: AlbumDetail | null = null;
  @State commentDraft: string = '';
  @State sendingComment: boolean = false;

  private albId: string = '';

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as AlbumDetailParam;
      this.albId = params.albId;
    }
    this.load();
  }

  onPageShow(): void {
    if (this.albId.length > 0) {
      this.load();
    }
  }

  async load(): Promise<void> {
    if (this.detail === null) {
      this.loading = true;
    }
    try {
      this.detail = await AppEnv.getInstance().api.get<AlbumDetail>(`/albums/${this.albId}`);
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private openEditor(): void {
    const params: AlbumEditorParam = { albId: this.albId };
    AppNav.push('pages/AlbumEditorPage', params);
  }

  private remove(): void {
    confirmDialog('删除相册', '删除后可在回收站中恢复，确定删除吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/albums/${this.albId}`);
        DataEvents.emit('albums');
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
      await AppEnv.getInstance().api.post<CommentNode>(`/albums/${this.albId}/comments`, body);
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

  private isLocked(media: AlbumMedia): boolean {
    return media.is_encrypted && media.file_url.length === 0;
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
  private mediaList(detail: AlbumDetail) {
    if (detail.media_items.length === 0) {
      Text('相册中还没有照片。')
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
        .width('100%')
    } else {
      ForEach(detail.media_items, (media: AlbumMedia) => {
        this.initialMedia(media)
      }, (media: AlbumMedia) => media.media_id)
    }
  }

  @Builder
  private initialMedia(media: AlbumMedia) {
    Column() {
      if (this.isLocked(media)) {
        Column({ space: 6 }) {
          AppIcon({ name: 'lock', iconSize: 30, color: $r('app.color.love_rose'), strokeWidth: 1.7 })
          Text('加密内容不可见')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        .height(220)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.love_outline'))
        .borderRadius(14)
      } else if (media.media_type === 'Video') {
        Stack({ alignContent: Alignment.Center }) {
          if (media.thumbnail_url !== null && media.thumbnail_url !== undefined && media.thumbnail_url.length > 0) {
            LoveImage({ path: media.thumbnail_url, imageRadius: 14 })
              .width('100%')
              .height(230)
          } else {
            Column({ space: 6 }) {
              AppIcon({ name: 'clapper', iconSize: 34, color: $r('app.color.love_secondary'), strokeWidth: 1.6 })
              Text('视频')
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
            }
            .width('100%')
            .height(230)
            .justifyContent(FlexAlign.Center)
            .backgroundColor($r('app.color.love_background'))
            .borderRadius(14)
          }
          Stack() {
            AppIcon({ name: 'play', iconSize: 26, color: Color.White, strokeWidth: 1.8, filled: true })
          }
          .width(54)
          .height(54)
          .borderRadius(27)
          .backgroundColor('#66000000')
        }
        .width('100%')
        .height(230)
      } else {
        LoveImage({
          path: media.thumbnail_url !== null && media.thumbnail_url !== undefined && media.thumbnail_url.length > 0 ? media.thumbnail_url : media.file_url,
          imageRadius: 14
        })
          .width('100%')
          .height(230)
      }
    }
    .width('100%')
    .padding({ bottom: 10 })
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
              LovePill({ text: `${this.detail.media_count} 项媒体`, tone: 'primary' })
              if (this.detail.is_encrypted) {
                LovePill({ text: '加密', icon: 'lock', tone: 'rose' })
              }
              if (!this.detail.is_public) {
                LovePill({ text: '私密', tone: 'lavender' })
              }
            }
            if (this.detail.description !== null && this.detail.description !== undefined && this.detail.description.length > 0) {
              Text(this.detail.description)
                .fontSize(14)
                .fontColor($r('app.color.love_secondary'))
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

          this.mediaList(this.detail)

          LoveSoftCard() {
            LoveSectionTitle({ text: `评论（${this.detail.comments.length}）` })
            if (this.detail.comments.length === 0) {
              Text('还没有评论，来说点什么吧。')
                .fontSize(13)
                .fontColor($r('app.color.love_secondary'))
            } else {
              ForEach(this.detail.comments, (comment: CommentNode) => {
                Column({ space: 4 }) {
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
                    ForEach(comment.replies, (reply: CommentNode) => {
                      Text(`${reply.author_nickname}：${reply.content}`)
                        .fontSize(13)
                        .fontColor($r('app.color.love_text'))
                        .width('100%')
                        .padding({ left: 14, top: 3 })
                    }, (reply: CommentNode) => reply.cid)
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
      PageHeader({ title: '相册详情' }) {
        this.headerActions()
      }
      this.detailBody()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
