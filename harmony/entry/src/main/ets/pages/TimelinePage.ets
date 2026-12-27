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
import { ACTION_MOMENT_CREATE, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { Ids } from '../core/ChatCrypto';
import { MediaService, PickedImage } from '../net/MediaService';
import {
  CommentCreate,
  CommentNode,
  Moment,
  MomentCreate,
  TimelineList
} from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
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
import { confirmDialog, toast } from '../design/Components';

@Component
struct MomentCard {
  @Prop moment: Moment = {
    mid: '',
    author_uid: '',
    author_nickname: '',
    content: '',
    media_urls: [],
    visibility: 'PartnersOnly',
    tags: [],
    timestamp: '',
    comments: []
  };
  @Prop selfUid: string = '';
  onComment: (mid: string) => void = () => {
  };
  onDelete: (mid: string) => void = () => {
  };

  private visibilityLabel(): string {
    if (this.moment.visibility === 'Public') return '公开';
    if (this.moment.visibility === 'Encrypted') return '加密';
    return '仅彼此';
  }

  private visibilityTone(): string {
    if (this.moment.visibility === 'Public') return 'mint';
    if (this.moment.visibility === 'Encrypted') return 'rose';
    return 'lavender';
  }

  build() {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text(this.moment.author_nickname)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_primary'))
          LovePill({ text: this.visibilityLabel(), tone: this.visibilityTone() })
          Blank()
          Text(Format.formatDateTime(Format.parseServerDate(this.moment.timestamp) ?? Date.now()))
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')

        if (this.moment.content.length > 0) {
          Text(this.moment.content)
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .width('100%')
        }
        if (this.moment.media_urls.length > 0) {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.moment.media_urls, (path: string, index: number) => {
                LoveImage({ path: path, imageRadius: 10 })
                  .width(96)
                  .height(96)
              }, (path: string, index: number) => `${index}-${path}`)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
        }
        if (this.moment.audio_url !== null && this.moment.audio_url !== undefined) {
          LovePill({
            text: `语音 ${this.moment.audio_duration_sec ?? 0} 秒`,
            icon: 'mic',
            tone: 'peach'
          })
        }
        if (this.moment.location !== null && this.moment.location !== undefined && this.moment.location.length > 0) {
          Row({ space: 4 }) {
            AppIcon({ name: 'map-pin', iconSize: 12, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
            Text(this.moment.location)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(VerticalAlign.Center)
        }
        if (this.moment.tags.length > 0) {
          Text(this.moment.tags.map((tag: string): string => `#${tag}`).join('  '))
            .fontSize(12)
            .fontColor($r('app.color.love_lavender'))
        }
        Row({ space: 14 }) {
          Text('评论')
            .fontSize(12)
            .fontColor($r('app.color.love_primary'))
            .onClick(() => {
              this.onComment(this.moment.mid);
            })
          Text(`${this.moment.comments.length} 条评论`)
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
            .layoutWeight(1)
          if (this.moment.author_uid === this.selfUid) {
            Text('删除')
              .fontSize(12)
              .fontColor($r('app.color.love_rose'))
              .onClick(() => {
                this.onDelete(this.moment.mid);
              })
          }
        }
        .width('100%')
      }
      .width('100%')
    }
  }
}

@Entry
@Component
struct TimelinePage {
  @State tab: number = 0;
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State moments: Moment[] = [];
  @State memories: Moment[] = [];
  @State memoriesLoaded: boolean = false;
  @State memoriesLoading: boolean = false;
  @State memoriesError: string = '';
  @State selfUid: string = '';

  @State showComposer: boolean = false;
  @State draft: string = '';
  @State visibilityIndex: number = 0;
  @State draftMedia: string[] = [];
  @State uploading: boolean = false;
  @State posting: boolean = false;
  @State composerError: string = '';

  @State showComments: boolean = false;
  @State commentTarget: Moment | null = null;
  @State commentDraft: string = '';
  @State commentSending: boolean = false;

  private outboxSub: number = -1;
  private dataSub: number = -1;
  private refreshSeq: number = 0;
  private momentsVersion: number = 0;
  private composerSession: number = 0;
  private commentSession: number = 0;
  private pendingKey: string = '';
  private pendingBody: string = '';

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_MOMENT_CREATE)) {
        this.refresh();
      }
    });
    this.dataSub = DataEvents.on('timeline', () => {
      this.refresh();
    });
  }

  aboutToDisappear(): void {
    if (this.outboxSub !== -1) {
      OutboxEvents.unsubscribe(this.outboxSub);
      this.outboxSub = -1;
    }
    if (this.dataSub !== -1) {
      DataEvents.off(this.dataSub);
      this.dataSub = -1;
    }
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    if (this.moments.length === 0) {
      this.loading = true;
    }
    try {
      const list = await AppEnv.getInstance().api.get<TimelineList>('/timeline', [
        new QueryParam('page', '1'),
        new QueryParam('page_size', '20'),
        new QueryParam('sort', 'desc')
      ]);
      if (seq !== this.refreshSeq) {
        return;
      }
      this.moments = list.items;
      this.momentsVersion += 1;
      this.error = '';
      this.mergeMomentsIntoMemories();
      this.syncCommentTarget();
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

  private syncCommentTarget(): void {
    const target = this.commentTarget;
    if (target === null) {
      return;
    }
    const latest = this.findMoment(target.mid);
    if (latest !== null) {
      this.commentTarget = latest;
    }
  }

  private mergeMomentsIntoMemories(): void {
    if (this.memories.length === 0 || this.moments.length === 0) {
      return;
    }
    const fresh: Moment[] = [];
    for (const memory of this.memories) {
      let replaced = memory;
      for (const moment of this.moments) {
        if (moment.mid === memory.mid) {
          replaced = moment;
          break;
        }
      }
      fresh.push(replaced);
    }
    this.memories = fresh;
  }

  private mergeMemoriesIntoMoments(): void {
    if (this.memories.length === 0 || this.moments.length === 0) {
      return;
    }
    const fresh: Moment[] = [];
    for (const moment of this.moments) {
      let replaced = moment;
      for (const memory of this.memories) {
        if (memory.mid === moment.mid) {
          replaced = memory;
          break;
        }
      }
      fresh.push(replaced);
    }
    this.moments = fresh;
  }

  private findMoment(mid: string): Moment | null {
    for (const moment of this.moments) {
      if (moment.mid === mid) {
        return moment;
      }
    }
    for (const moment of this.memories) {
      if (moment.mid === mid) {
        return moment;
      }
    }
    return null;
  }

  async loadMemories(): Promise<void> {
    if (this.memoriesLoaded || this.memoriesLoading) {
      return;
    }
    const momentsVersionAtStart = this.momentsVersion;
    this.memoriesLoading = true;
    this.memoriesError = '';
    try {
      this.memories = await AppEnv.getInstance().api.get<Moment[]>('/timeline/memories');
      if (momentsVersionAtStart !== this.momentsVersion) {
        // moments were refreshed while this request was in flight; keep them as
        // the source of truth and force a memories reload on the next visit.
        this.memoriesLoaded = false;
      } else {
        this.memoriesLoaded = true;
        this.mergeMemoriesIntoMoments();
      }
      this.syncCommentTarget();
    } catch (loadError) {
      this.memoriesError = ApiError.describe(loadError as Object);
    } finally {
      this.memoriesLoading = false;
    }
  }

  private async handlePullRefresh(): Promise<void> {
    if (this.tab === 1) {
      this.memoriesLoaded = false;
      await this.loadMemories();
      this.refreshing = false;
      return;
    }
    await this.refresh();
  }

  private openComposer(): void {
    this.composerSession += 1;
    this.pendingKey = '';
    this.pendingBody = '';
    this.draft = '';
    this.visibilityIndex = 0;
    this.draftMedia = [];
    this.composerError = '';
    this.uploading = false;
    this.posting = false;
    this.showComposer = true;
  }

  private async pickImages(): Promise<void> {
    if (this.uploading) {
      return;
    }
    const session = this.composerSession;
    const remaining = 9 - this.draftMedia.length;
    if (remaining <= 0) {
      this.composerError = '最多添加 9 张图片';
      return;
    }
    const picked: PickedImage[] = await MediaService.pickImages(remaining);
    if (picked.length === 0 || session !== this.composerSession || !this.showComposer) {
      return;
    }
    this.uploading = true;
    this.composerError = '';
    try {
      for (const image of picked) {
        if (session !== this.composerSession || !this.showComposer) {
          break;
        }
        if (this.draftMedia.length >= 9) {
          break;
        }
        const uploaded = await MediaService.uploadImage(image.bytes, '/uploads/timeline');
        if (session !== this.composerSession || !this.showComposer) {
          break;
        }
        const next = this.draftMedia.slice();
        next.push(uploaded.url);
        this.draftMedia = next;
      }
    } catch (uploadError) {
      if (session === this.composerSession && this.showComposer) {
        this.composerError = ApiError.describe(uploadError as Object);
      }
    } finally {
      if (session === this.composerSession) {
        this.uploading = false;
      }
    }
  }

  private removeDraftMedia(index: number): void {
    const next: string[] = [];
    for (let i = 0; i < this.draftMedia.length; i++) {
      if (i !== index) {
        next.push(this.draftMedia[i]);
      }
    }
    this.draftMedia = next;
  }

  private async postMoment(): Promise<void> {
    const content = this.draft.trim();
    if (content.length === 0 && this.draftMedia.length === 0) {
      this.composerError = '写点什么或添加图片吧';
      return;
    }
    if (this.posting) {
      return;
    }
    const body: MomentCreate = {
      content: content,
      media_urls: this.draftMedia.slice(),
      visibility: this.visibilityIndex === 1 ? 'Public' : 'PartnersOnly'
    };
    const bodyJson = JSON.stringify(body);
    let key = this.pendingKey;
    if (key.length === 0 || this.pendingBody !== bodyJson) {
      key = Ids.next();
      this.pendingKey = key;
      this.pendingBody = bodyJson;
    }
    const session = this.composerSession;
    const scope = AppEnv.getInstance().outbox.captureScope();
    this.posting = true;
    this.composerError = '';
    try {
      await AppEnv.getInstance().api.post<Moment>('/timeline', body, key);
      if (session === this.composerSession) {
        this.pendingKey = '';
        this.pendingBody = '';
        this.message = '已发布';
        this.showComposer = false;
      }
      await this.refresh();
      DataEvents.emit('timeline');
    } catch (postError) {
      if (postError instanceof ApiError && postError.isTransport) {
        if (await AppEnv.getInstance().outbox.enqueue(ACTION_MOMENT_CREATE, bodyJson, key, scope)) {
          if (session === this.composerSession) {
            this.pendingKey = '';
            this.pendingBody = '';
            this.message = '已离线保存，将在恢复网络后自动发布';
            this.showComposer = false;
          }
          DataEvents.emit('timeline');
        } else if (session === this.composerSession) {
          this.composerError = '离线暂存失败，动态未保存，请稍后重试';
        }
      } else if (session === this.composerSession) {
        this.composerError = ApiError.describe(postError as Object);
      }
    } finally {
      if (session === this.composerSession) {
        this.posting = false;
      }
    }
  }

  private openComments(mid: string): void {
    const target = this.findMoment(mid);
    if (target === null) {
      toast('找不到这条动态，请刷新后重试');
      return;
    }
    this.commentSession += 1;
    this.commentTarget = target;
    this.commentDraft = '';
    this.commentSending = false;
    this.showComments = true;
  }

  private async sendComment(): Promise<void> {
    const target = this.commentTarget;
    if (target === null || this.commentSending) {
      return;
    }
    const draftAtSend = this.commentDraft;
    const text = draftAtSend.trim();
    if (text.length === 0) {
      return;
    }
    const session = this.commentSession;
    const targetInMemories = this.memories.some((item: Moment): boolean => item.mid === target.mid);
    this.commentSending = true;
    try {
      const body: CommentCreate = { content: text };
      await AppEnv.getInstance().api.post<CommentNode>(`/timeline/${target.mid}/comments`, body);
      if (session === this.commentSession && this.commentDraft === draftAtSend) {
        this.commentDraft = '';
      }
      await this.refresh();
      if (targetInMemories) {
        this.memoriesLoaded = false;
        await this.loadMemories();
        this.syncCommentTarget();
      }
      if (session === this.commentSession) {
        toast('评论已发送');
      }
    } catch (commentError) {
      if (session === this.commentSession) {
        toast(ApiError.describe(commentError as Object));
      }
    } finally {
      if (session === this.commentSession) {
        this.commentSending = false;
      }
    }
  }

  private deleteMoment(mid: string): void {
    confirmDialog('删除动态', '删除后可在回收站中恢复，确定删除吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/timeline/${mid}`);
        this.moments = this.moments.filter((item: Moment): boolean => item.mid !== mid);
        this.memories = this.memories.filter((item: Moment): boolean => item.mid !== mid);
        this.message = '已删除';
        DataEvents.emit('timeline');
      } catch (deleteError) {
        this.message = ApiError.describe(deleteError as Object);
      }
    });
  }

  @Builder
  private commentsSheet() {
    ModalSheet({
      title: '评论',
      onClose: () => {
        if (this.commentSending) {
          return;
        }
        this.showComments = false;
        this.commentTarget = null;
        this.commentSession += 1;
      }
    }) {
      Column({ space: 12 }) {
        if (this.commentTarget === null || this.commentTarget.comments.length === 0) {
          LoveEmptyState({ icon: 'message', title: '还没有评论', message: '说点什么吧。' })
        } else {
          ForEach(this.commentTarget.comments, (comment: CommentNode) => {
            Column({ space: 6 }) {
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
                Column({ space: 6 }) {
                  ForEach(comment.replies, (reply: CommentNode) => {
                    Column({ space: 2 }) {
                      Text(reply.author_nickname)
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_primary'))
                      Text(reply.content)
                        .fontSize(13)
                        .fontColor($r('app.color.love_text'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .width('100%')
                    .padding(8)
                    .backgroundColor($r('app.color.love_surface'))
                    .borderRadius(10)
                  }, (reply: CommentNode) => reply.cid)
                }
                .width('100%')
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding({ bottom: 8 })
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
        LovePrimaryButton({
          title: '发送评论',
          loading: this.commentSending,
          onTap: () => {
            this.sendComment();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private composerSheet() {
    ModalSheet({
      title: '发布动态',
      onClose: () => {
        if (this.uploading || this.posting) {
          return;
        }
        this.showComposer = false;
        this.composerSession += 1;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '此刻想说的话',
          value: this.draft,
          placeholder: '记录现在的心情或故事…',
          multiline: true,
          minHeight: 110,
          onChange: (value: string) => {
            this.draft = value;
          }
        })
        Row({ space: 10 }) {
          Button(this.uploading ? '上传中…' : '添加图片', { type: ButtonType.Capsule })
            .fontSize(13)
            .fontColor($r('app.color.love_primary'))
            .backgroundColor('#1FB44A6F')
            .height(36)
            .enabled(!this.uploading)
            .onClick(() => {
              this.pickImages();
            })
          Text(`${this.draftMedia.length}/9`)
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
        }
        if (this.draftMedia.length > 0) {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.draftMedia, (path: string, index: number) => {
                Stack({ alignContent: Alignment.TopEnd }) {
                  LoveImage({ path: path, imageRadius: 10 })
                    .width(84)
                    .height(84)
                  Stack() {
                    AppIcon({ name: 'close', iconSize: 11, color: Color.White, strokeWidth: 2.4 })
                  }
                  .width(22)
                  .height(22)
                  .borderRadius(11)
                  .backgroundColor('#99000000')
                  .accessibilityText('移除图片')
                  .onClick(() => {
                    this.removeDraftMedia(index);
                  })
                }
              }, (path: string, index: number) => `${index}-${path}`)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
        }
        Text('可见范围')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        SegmentTabs({
          labels: ['仅彼此', '公开'],
          selected: this.visibilityIndex,
          onSelect: (index: number) => {
            this.visibilityIndex = index;
          }
        })
        LoveErrorBanner({ message: this.composerError })
        LovePrimaryButton({
          title: '发布',
          loading: this.posting,
          usable: !this.uploading,
          onTap: () => {
            this.postMoment();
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
        if (this.tab === 0) {
          if (this.loading) {
            LoveLoadingView()
          } else if (this.error.length > 0 && this.moments.length === 0) {
            LoveErrorView({
              message: this.error,
              onRetry: () => {
                this.refresh();
              }
            })
          } else if (this.moments.length === 0) {
            LoveEmptyState({ icon: 'sparkles', title: '还没有动态', message: '记录第一条此刻的心情吧。' })
          } else {
            ForEach(this.moments, (moment: Moment) => {
              MomentCard({
                moment: moment,
                selfUid: this.selfUid,
                onComment: (mid: string) => {
                  this.openComments(mid);
                },
                onDelete: (mid: string) => {
                  this.deleteMoment(mid);
                }
              })
            }, (moment: Moment) => moment.mid)
          }
        } else {
          if (this.memoriesLoading) {
            LoveLoadingView()
          } else if (this.memoriesError.length > 0) {
            LoveErrorView({
              message: this.memoriesError,
              onRetry: () => {
                this.memoriesLoaded = false;
                this.loadMemories();
              }
            })
          } else if (this.memories.length === 0) {
            LoveEmptyState({ icon: 'history', title: '还没有往期回忆', message: '过去的今天留下的记录会出现在这里。' })
          } else {
            ForEach(this.memories, (moment: Moment) => {
              MomentCard({
                moment: moment,
                selfUid: this.selfUid,
                onComment: (mid: string) => {
                  this.openComments(mid);
                },
                onDelete: (mid: string) => {
                  this.deleteMoment(mid);
                }
              })
            }, (moment: Moment) => moment.mid)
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
        PageHeader({ title: '时间线' })
        SegmentTabs({
          labels: ['动态', '回忆'],
          selected: this.tab,
          onSelect: (index: number) => {
            this.tab = index;
            if (index === 1) {
              this.loadMemories();
            }
          }
        })
          .padding({ left: 16, right: 16, top: 4, bottom: 4 })
        Refresh({ refreshing: $$this.refreshing }) {
          this.pageBody()
        }
        .onRefreshing(() => {
          this.handlePullRefresh();
        })
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')

      LoveFab({
        title: '发布动态',
        onTap: () => {
          this.openComposer();
          }
      })

      if (this.showComposer) {
        this.composerSheet()
      }
      if (this.showComments) {
        this.commentsSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
