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
import { DataEvents } from '../app/OutboxSyncer';
import { AppNav } from '../app/SessionStore';
import { ApiError } from '../core/Format';
import { AlbumSummary, Page } from '../core/Models';
import { AlbumDetailParam } from '../core/Models';
import { Format } from '../core/Format';
import {
  LoveEmptyState,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePill,
  LoveSoftCard,
  TopBar
} from '../design/Components';

@Component
export struct AlbumsTab {
  @State loading: boolean = true;
  @State error: string = '';
  @State refreshing: boolean = false;
  @State albums: AlbumSummary[] = [];

  private dataSub: number = -1;
  private requestSeq: number = 0;

  aboutToAppear(): void {
    this.refresh();
    this.dataSub = DataEvents.on('albums', () => {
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
    if (this.albums.length === 0) {
      this.loading = true;
    }
    try {
      const page = await AppEnv.getInstance().api.get<Page<AlbumSummary>>('/albums');
      if (seq !== this.requestSeq) {
        return;
      }
      this.albums = page.items;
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

  private openDetail(albId: string): void {
    const params: AlbumDetailParam = { albId: albId };
    AppNav.push('pages/AlbumDetailPage', params);
  }

  @Builder
  private listBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.albums.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.albums.length === 0) {
          LoveEmptyState({
            icon: '🖼',
            title: '还没有相册',
            message: '创建第一个相册，收藏两个人的照片。'
          })
        } else {
          ForEach(this.albums, (album: AlbumSummary) => {
            Column() {
              LoveSoftCard() {
              Column({ space: 8 }) {
                if (album.cover_url !== null && album.cover_url !== undefined && album.cover_url.length > 0) {
                  LoveImage({ path: album.cover_url, imageRadius: 14 })
                    .width('100%')
                    .height(170)
                } else {
                  Column() {
                    Text('🖼')
                      .fontSize(40)
                  }
                  .width('100%')
                  .height(170)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor($r('app.color.love_background'))
                  .borderRadius(14)
                }
                Row({ space: 6 }) {
                  Text(album.title)
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (album.is_encrypted) {
                    LovePill({ text: '🔒 加密', tone: 'rose' })
                  }
                  if (!album.is_public) {
                    LovePill({ text: '私密', tone: 'lavender' })
                  }
                }
                .width('100%')
                if (album.description !== null && album.description !== undefined && album.description.length > 0) {
                  Text(album.description)
                    .fontSize(13)
                    .fontColor($r('app.color.love_secondary'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                Row({ space: 8 }) {
                  Text(`${album.media_count} 张 · ${album.author_nickname}`)
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                    .layoutWeight(1)
                  if (album.tags.length > 0) {
                    Text(album.tags.map((tag: string): string => `#${tag}`).join(' '))
                      .fontSize(11)
                      .fontColor($r('app.color.love_lavender'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .width('100%')
                }
                .width('100%')
              }
            }
            .width('100%')
            .onClick(() => {
              this.openDetail(album.alb_id);
            })
          }, (album: AlbumSummary) => album.alb_id)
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
        TopBar({ title: '相册' })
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

      Button('＋ 新建相册', { type: ButtonType.Capsule })
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .height(44)
        .padding({ left: 18, right: 18 })
        .backgroundColor($r('app.color.love_rose'))
        .margin(20)
        .onClick(() => {
          AppNav.push('pages/AlbumEditorPage');
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
