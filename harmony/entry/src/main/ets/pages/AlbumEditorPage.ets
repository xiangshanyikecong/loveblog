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
import { MediaService, PickedImage } from '../net/MediaService';
import {
  AlbumDetail,
  AlbumMedia,
  AlbumMediaInput,
  AlbumUpsert,
  UploadResult
} from '../core/Format';
import { AlbumEditorParam } from '../core/Format';
import { optionalTrim, parseTags } from '../core/Format';
import {
  AppIcon,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveTextField,
  PageHeader
} from '../design/Components';
import { toast } from '../design/Components';

@Entry
@Component
struct AlbumEditorPage {
  @State loading: boolean = false;
  @State detailLoaded: boolean = false;
  @State saving: boolean = false;
  @State uploading: boolean = false;
  @State error: string = '';
  @State titleDraft: string = '';
  @State descriptionDraft: string = '';
  @State tagsDraft: string = '';
  @State uploads: UploadResult[] = [];

  private albId: string = '';
  private existingTags: string[] = [];
  private tagsDirty: boolean = false;
  private existingItems: AlbumMediaInput[] = [];
  private existingCover: string = '';
  private isEncrypted: boolean = false;
  private isPublic: boolean = true;
  private albumVisibility: string = 'public';

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as AlbumEditorParam;
      if (params.albId !== undefined && params.albId.length > 0) {
        this.albId = params.albId;
      }
    }
    if (this.albId.length > 0) {
      this.loadDetail();
    }
  }

  private async loadDetail(): Promise<void> {
    this.loading = true;
    this.detailLoaded = false;
    this.error = '';
    try {
      const detail = await AppEnv.getInstance().api.get<AlbumDetail>(`/albums/${this.albId}`);
      this.titleDraft = detail.title;
      this.descriptionDraft = detail.description ?? '';
      this.existingTags = detail.tags.slice();
      this.tagsDraft = detail.tags.join(', ');
      this.tagsDirty = false;
      this.existingCover = detail.cover_url ?? '';
      this.isEncrypted = detail.is_encrypted;
      this.isPublic = detail.is_public;
      this.albumVisibility = detail.visibility;
      const items: AlbumMediaInput[] = [];
      for (const media of detail.media_items) {
        items.push({
          media_type: media.media_type,
          file_url: media.file_url,
          thumbnail_url: media.thumbnail_url,
          file_size: media.file_size,
          mime_type: media.mime_type,
          is_encrypted: media.is_encrypted
        });
      }
      this.existingItems = items;
      this.detailLoaded = true;
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private async pickImages(): Promise<void> {
    if (this.saving || this.uploading || this.uploads.length >= 9) {
      return;
    }
    const picked: PickedImage[] = await MediaService.pickImages(9 - this.uploads.length);
    if (picked.length === 0 || this.saving) {
      return;
    }
    this.uploading = true;
    this.error = '';
    try {
      for (const image of picked) {
        if (this.saving) {
          return;
        }
        const uploaded = await MediaService.uploadImage(image.bytes, '/uploads/albums');
        if (this.saving) {
          return;
        }
        const next = this.uploads.slice();
        next.push(uploaded);
        this.uploads = next;
      }
    } catch (uploadError) {
      if (!this.saving) {
        this.error = ApiError.describe(uploadError as Object);
      }
    } finally {
      this.uploading = false;
    }
  }

  private removeUpload(index: number): void {
    if (this.saving) {
      return;
    }
    const next: UploadResult[] = [];
    for (let i = 0; i < this.uploads.length; i++) {
      if (i !== index) {
        next.push(this.uploads[i]);
      }
    }
    this.uploads = next;
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.albId.length > 0 && !this.detailLoaded) {
      this.error = '相册详情尚未加载，请先重试加载';
      return;
    }
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.error = '请输入相册标题';
      return;
    }
    const mediaItems: AlbumMediaInput[] = this.existingItems.slice();
    for (const upload of this.uploads) {
      mediaItems.push({
        media_type: 'Image',
        file_url: upload.url,
        thumbnail_url: upload.thumbnail_url,
        file_size: upload.size,
        mime_type: upload.content_type,
        is_encrypted: false
      });
    }
    const cover = this.uploads.length > 0 ? this.uploads[0].url : (this.existingCover.length > 0 ? this.existingCover : null);
    const payload: AlbumUpsert = {
      title: title,
      description: optionalTrim(this.descriptionDraft),
      cover_url: cover,
      is_encrypted: this.isEncrypted,
      is_public: this.isPublic,
      visibility: this.albumVisibility,
      tags: this.tagsDirty ? parseTags(this.tagsDraft) : this.existingTags.slice(),
      media_items: mediaItems
    };
    this.saving = true;
    this.error = '';
    try {
      if (this.albId.length > 0) {
        await AppEnv.getInstance().api.put<AlbumDetail>(`/albums/${this.albId}`, payload);
      } else {
        await AppEnv.getInstance().api.post<AlbumDetail>('/albums', payload);
      }
      DataEvents.emit('albums');
      toast('已保存');
      AppNav.back();
    } catch (saveError) {
      this.error = ApiError.describe(saveError as Object);
    } finally {
      this.saving = false;
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSoftCard() {
          Column({ space: 12 }) {
            LoveTextField({
              label: '相册标题',
              value: this.titleDraft,
              usable: !this.saving,
              placeholder: '例如：我们的第一次旅行',
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.titleDraft = value;
              }
            })
            LoveTextField({
              label: '描述（可选）',
              value: this.descriptionDraft,
              usable: !this.saving,
              placeholder: '记录这个相册的故事…',
              multiline: true,
              minHeight: 80,
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.descriptionDraft = value;
              }
            })
            LoveTextField({
              label: '标签（逗号分隔）',
              value: this.tagsDraft,
              usable: !this.saving,
              placeholder: '旅行, 夏天',
              onChange: (value: string) => {
                if (this.saving) {
                  return;
                }
                this.tagsDraft = value;
                this.tagsDirty = true;
              }
            })
            LoveSectionTitle({ text: '添加照片' })
            if (this.existingItems.length > 0) {
              Text(`相册中原有 ${this.existingItems.length} 项媒体，保存时会保留。`)
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
            Row({ space: 10 }) {
              Button(this.uploading ? '上传中…' : '从图库选择', { type: ButtonType.Capsule })
                .fontSize(13)
                .fontColor($r('app.color.love_primary'))
                .backgroundColor('#1FB44A6F')
                .height(36)
                .enabled(!this.saving && !this.uploading && this.uploads.length < 9)
                .onClick(() => {
                  if (this.saving) {
                    return;
                  }
                  this.pickImages();
                })
              if (this.uploads.length > 0) {
                Text(`本次新增 ${this.uploads.length} 张`)
                  .fontSize(12)
                  .fontColor($r('app.color.love_secondary'))
              }
            }
            if (this.uploads.length > 0) {
              Scroll() {
                Row({ space: 8 }) {
                  ForEach(this.uploads, (upload: UploadResult, index: number) => {
                    Stack({ alignContent: Alignment.TopEnd }) {
                      LoveImage({ path: upload.url, imageRadius: 10 })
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
                      .enabled(!this.saving)
                      .onClick(() => {
                        if (this.saving) {
                          return;
                        }
                          this.removeUpload(index);
                        })
                    }
                  }, (upload: UploadResult, index: number) => upload.url)
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }
            LoveErrorBanner({ message: this.error })
            LovePrimaryButton({
              title: this.albId.length > 0 ? '保存' : '创建相册',
              loading: this.saving,
              usable: !this.uploading && !this.saving,
              onTap: () => {
                this.save();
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
      PageHeader({ title: this.albId.length > 0 ? '编辑相册' : '新建相册' })
      if (this.loading) {
        LoveLoadingView()
      } else if (this.albId.length > 0 && !this.detailLoaded) {
        LoveErrorView({
          message: this.error.length > 0 ? this.error : '加载相册详情失败',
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
