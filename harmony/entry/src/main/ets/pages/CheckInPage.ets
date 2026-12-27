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
import { ACTION_CHECKIN_CREATE, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { Ids } from '../core/ChatCrypto';
import { MediaService, PickedImage } from '../net/MediaService';
import {
  CheckIn,
  CheckInCreate,
  CheckInList
} from '../core/Format';
import { Format } from '../core/Format';
import { optionalTrim } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';

@Entry
@Component
struct CheckInPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State loadingMore: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: CheckIn[] = [];
  @State hasNext: boolean = false;
  @State page: number = 1;

  @State showEditor: boolean = false;
  @State contentDraft: string = '';
  @State draftMedia: string[] = [];
  @State uploading: boolean = false;
  @State submitting: boolean = false;
  @State formError: string = '';

  private outboxSub: number = -1;
  private draftGeneration: number = 0;
  private listGeneration: number = 0;

  aboutToAppear(): void {
    this.refresh();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_CHECKIN_CREATE)) {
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

  private async fetchPage(page: number): Promise<CheckInList> {
    return AppEnv.getInstance().api.get<CheckInList>('/checkins', [
      new QueryParam('page', `${page}`),
      new QueryParam('page_size', '20')
    ]);
  }

  async refresh(): Promise<void> {
    const generation = ++this.listGeneration;
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const list = await this.fetchPage(1);
      if (generation !== this.listGeneration) {
        return;
      }
      this.items = list.items;
      this.page = list.page;
      this.hasNext = list.has_next;
      this.error = '';
    } catch (loadError) {
      if (generation !== this.listGeneration) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (generation === this.listGeneration) {
        this.loading = false;
        this.refreshing = false;
        this.loadingMore = false;
      }
    }
  }

  async loadMore(): Promise<void> {
    if (this.loadingMore || !this.hasNext) {
      return;
    }
    const generation = this.listGeneration;
    this.loadingMore = true;
    try {
      const list = await this.fetchPage(this.page + 1);
      if (generation !== this.listGeneration) {
        return;
      }
      const next = this.items.slice();
      for (const item of list.items) {
        if (!next.some((known: CheckIn): boolean => known.cid === item.cid)) {
          next.push(item);
        }
      }
      this.items = next;
      this.page = list.page;
      this.hasNext = list.has_next;
    } catch (loadError) {
      if (generation !== this.listGeneration) {
        return;
      }
      this.message = ApiError.describe(loadError as Object);
    } finally {
      if (generation === this.listGeneration) {
        this.loadingMore = false;
      }
    }
  }

  private openEditor(): void {
    this.draftGeneration += 1;
    this.uploading = false;
    this.contentDraft = '';
    this.draftMedia = [];
    this.formError = '';
    this.showEditor = true;
  }

  private closeEditor(): void {
    this.draftGeneration += 1;
    this.uploading = false;
    this.showEditor = false;
  }

  private async pickPhotos(): Promise<void> {
    if (this.uploading) {
      return;
    }
    const generation = this.draftGeneration;
    const picked: PickedImage[] = await MediaService.pickImages(9 - this.draftMedia.length);
    if (generation !== this.draftGeneration || !this.showEditor) {
      return;
    }
    if (picked.length === 0) {
      return;
    }
    this.uploading = true;
    this.formError = '';
    try {
      for (const image of picked) {
        if (generation !== this.draftGeneration || !this.showEditor) {
          return;
        }
        const uploaded = await MediaService.uploadImage(image.bytes, '/uploads/checkin');
        if (generation !== this.draftGeneration || !this.showEditor) {
          return;
        }
        const next = this.draftMedia.slice();
        next.push(uploaded.url);
        this.draftMedia = next;
      }
    } catch (uploadError) {
      if (generation !== this.draftGeneration || !this.showEditor) {
        return;
      }
      this.formError = ApiError.describe(uploadError as Object);
    } finally {
      if (generation === this.draftGeneration) {
        this.uploading = false;
      }
    }
  }

  private removePhoto(index: number): void {
    const next: string[] = [];
    for (let i = 0; i < this.draftMedia.length; i++) {
      if (i !== index) {
        next.push(this.draftMedia[i]);
      }
    }
    this.draftMedia = next;
  }

  private async submit(): Promise<void> {
    const content = optionalTrim(this.contentDraft);
    if (content === null && this.draftMedia.length === 0) {
      this.formError = '写点什么或添加照片吧';
      return;
    }
    const generation = this.draftGeneration;
    const body: CheckInCreate = {
      content: content,
      media_urls: this.draftMedia.slice()
    };
    const key = Ids.next();
    const scope = AppEnv.getInstance().outbox.captureScope();
    this.submitting = true;
    this.formError = '';
    try {
      await AppEnv.getInstance().api.postVoid('/checkins', body, key);
      this.message = '报备已发送';
      if (generation === this.draftGeneration) {
        this.closeEditor();
      }
      await this.refresh();
    } catch (submitError) {
      if (submitError instanceof ApiError && submitError.isTransport) {
        if (await AppEnv.getInstance().outbox.enqueue(ACTION_CHECKIN_CREATE, JSON.stringify(body), key, scope)) {
          this.message = '已离线暂存，将在恢复网络后自动发送';
          if (generation === this.draftGeneration) {
            this.closeEditor();
          }
        } else if (generation === this.draftGeneration) {
          this.formError = '离线暂存失败，报备未保存，请稍后重试';
        }
      } else if (generation === this.draftGeneration) {
        this.formError = ApiError.describe(submitError as Object);
      }
    } finally {
      this.submitting = false;
    }
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: '新建报备',
      sheetHeight: '88%',
      onClose: () => {
        this.closeEditor();
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '此刻想说的',
          value: this.contentDraft,
          placeholder: '分享你在做什么、在哪里…',
          multiline: true,
          minHeight: 100,
          onChange: (value: string) => {
            this.contentDraft = value;
          }
        })
        LoveSectionTitle({ text: '照片' })
        Row({ space: 10 }) {
          Button(this.uploading ? '上传中…' : '添加照片', { type: ButtonType.Capsule })
            .fontSize(13)
            .fontColor($r('app.color.love_primary'))
            .backgroundColor('#1FB44A6F')
            .height(36)
            .enabled(!this.uploading && this.draftMedia.length < 9)
            .onClick(() => {
              this.pickPhotos();
            })
          if (this.draftMedia.length > 0) {
            Text(`已添加 ${this.draftMedia.length} 张`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          }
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
                    this.removePhoto(index);
                  })
                }
              }, (path: string, index: number) => `${index}-${path}`)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
        }
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: '发送报备',
          loading: this.submitting || this.uploading,
          onTap: () => {
            this.submit();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private locationLine(item: CheckIn) {
    if (item.location_status === 'resolved' && item.location_text !== null && item.location_text !== undefined) {
      Row({ space: 4 }) {
        AppIcon({ name: 'map-pin', iconSize: 12, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
        Text(item.location_text)
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Center)
    } else if (item.location_status === 'permission_denied') {
      Row({ space: 4 }) {
        AppIcon({ name: 'map-pin', iconSize: 12, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
        Text('未授权定位')
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
      }
      .alignItems(VerticalAlign.Center)
    } else if (item.location_status === 'lookup_failed') {
      Row({ space: 4 }) {
        AppIcon({ name: 'map-pin', iconSize: 12, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
        Text('位置解析失败')
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
      }
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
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
          LoveEmptyState({ icon: 'map-pin', title: '还没有报备', message: '告诉 Ta 你现在在哪里、在做什么。' })
        } else {
          ForEach(this.items, (item: CheckIn) => {
            LoveSoftCard() {
              Column({ space: 8 }) {
                Row({ space: 6 }) {
                  Text(item.author_nickname)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .layoutWeight(1)
                  Text(Format.formatDateTime(Format.parseServerDate(item.created_at) ?? Date.now()))
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .width('100%')
                if (item.content !== null && item.content !== undefined && item.content.length > 0) {
                  Text(item.content)
                    .fontSize(14)
                    .fontColor($r('app.color.love_text'))
                    .width('100%')
                }
                if (item.media_urls.length > 0) {
                  Scroll() {
                    Row({ space: 8 }) {
                      ForEach(item.media_urls, (path: string, index: number) => {
                        LoveImage({ path: path, imageRadius: 10 })
                          .width(110)
                          .height(110)
                      }, (path: string, index: number) => `${index}-${path}`)
                    }
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                }
                this.locationLine(item)
              }
              .width('100%')
            }
          }, (item: CheckIn) => item.cid)
          if (this.hasNext) {
            Text(this.loadingMore ? '加载中…' : '加载更多')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_primary'))
              .padding(10)
              .onClick(() => {
                this.loadMore();
              })
          }
        }
        Column().height(70)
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
        PageHeader({ title: '报备' })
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
        title: '新建报备',
        onTap: () => {
          this.openEditor();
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
