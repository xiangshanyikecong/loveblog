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
import { ApiError } from '../net/ApiError';
import { QueryParam } from '../net/ApiClient';
import { RecycleItem, RecycleList } from '../core/Models';
import { Format } from '../core/Format';
import {
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSoftCard,
  LoveSuccessBanner,
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { confirmDialog } from '../design/Components';

const RECYCLE_FILTERS: string[] = ['全部', '文章', '相册', '纪念日', '动态', '留言'];
const RECYCLE_TYPES: string[] = ['', 'article', 'album', 'event', 'moment', 'message'];

@Entry
@Component
struct RecycleBinPage {
  @State filterIndex: number = 0;
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State working: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: RecycleItem[] = [];
  @State total: number = 0;

  private refreshSeq: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    this.refreshSeq += 1;
    const seq = this.refreshSeq;
    const filterIndex = this.filterIndex;
    if (this.items.length === 0) {
      this.loading = true;
    }
    const query: QueryParam[] = [];
    const type = RECYCLE_TYPES[filterIndex];
    if (type.length > 0) {
      query.push(new QueryParam('type', type));
    }
    try {
      const page = await AppEnv.getInstance().api.get<RecycleList>('/recycle-bin', query);
      if (seq !== this.refreshSeq || filterIndex !== this.filterIndex) {
        return;
      }
      this.items = page.items;
      this.total = page.total;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.refreshSeq || filterIndex !== this.filterIndex) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.refreshSeq && filterIndex === this.filterIndex) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private typeLabel(type: string): string {
    if (type === 'article') return '文章';
    if (type === 'album') return '相册';
    if (type === 'event') return '纪念日';
    if (type === 'moment') return '动态';
    if (type === 'message') return '留言';
    return type;
  }

  private typeTone(type: string): string {
    if (type === 'article') return 'primary';
    if (type === 'album') return 'peach';
    if (type === 'event') return 'lavender';
    if (type === 'moment') return 'rose';
    if (type === 'message') return 'mint';
    return 'secondary';
  }

  private async restore(item: RecycleItem): Promise<void> {
    if (this.working) {
      return;
    }
    this.working = true;
    try {
      await AppEnv.getInstance().api.postVoid(`/recycle-bin/${item.type}/${item.id}/restore`);
      this.message = '已恢复';
      this.error = '';
      DataEvents.emit(item.type === 'article' ? 'articles' : (item.type === 'album' ? 'albums' : (item.type === 'moment' ? 'timeline' : (item.type === 'message' ? 'messages' : 'events'))));
      await this.refresh();
    } catch (error) {
      this.error = ApiError.describe(error as Object);
      this.message = '';
    } finally {
      this.working = false;
    }
  }

  private purge(item: RecycleItem): void {
    confirmDialog('彻底删除', `确定彻底删除「${item.title}」吗？此操作不可恢复。`, async () => {
      this.working = true;
      try {
        await AppEnv.getInstance().api.delVoid(`/recycle-bin/${item.type}/${item.id}`);
        this.message = '已彻底删除';
        this.error = '';
        await this.refresh();
      } catch (error) {
        this.error = ApiError.describe(error as Object);
        this.message = '';
      } finally {
        this.working = false;
      }
    });
  }

  private emptyBin(): void {
    confirmDialog('清空回收站', '将彻底删除回收站中的全部内容，且不可恢复。确定继续吗？', async () => {
      this.working = true;
      try {
        await AppEnv.getInstance().api.delVoid('/recycle-bin');
        this.message = '回收站已清空';
        this.error = '';
        await this.refresh();
      } catch (error) {
        this.error = ApiError.describe(error as Object);
        this.message = '';
      } finally {
        this.working = false;
      }
    });
  }

  @Builder
  private headerAction() {
    Text('清空')
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.items.length > 0 ? $r('app.color.love_rose') : $r('app.color.love_secondary'))
      .padding(6)
      .onClick(() => {
        if (this.items.length > 0 && !this.working) {
          this.emptyBin();
        }
      })
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 10 }) {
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
        } else {
          if (this.error.length > 0) {
            LoveErrorBanner({ message: this.error })
          }
          if (this.items.length === 0) {
            LoveEmptyState({ icon: '🗑', title: '回收站是空的', message: '删除的内容会暂存在这里。' })
          } else {
            ForEach(this.items, (item: RecycleItem) => {
              LoveSoftCard() {
                Row({ space: 10 }) {
                  Column({ space: 5 }) {
                    Row({ space: 6 }) {
                      LovePill({ text: this.typeLabel(item.type), tone: this.typeTone(item.type) })
                      Text(item.title)
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_text'))
                        .maxLines(2)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                    }
                    .width('100%')
                    Text(`删除于 ${Format.formatDateTime(Format.parseServerDate(item.deleted_at) ?? Date.now())}`)
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Column({ space: 8 }) {
                    Text('恢复')
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                      .onClick(() => {
                        this.restore(item);
                      })
                    Text('彻底删除')
                      .fontSize(12)
                      .fontColor($r('app.color.love_rose'))
                      .onClick(() => {
                        this.purge(item);
                      })
                  }
                  .alignItems(HorizontalAlign.End)
                }
                .width('100%')
              }
            }, (item: RecycleItem) => `${item.type}-${item.id}`)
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
      PageHeader({ title: '回收站' }) {
        this.headerAction()
      }
      SegmentTabs({
        labels: RECYCLE_FILTERS,
        selected: this.filterIndex,
        onSelect: (index: number) => {
          this.filterIndex = index;
          this.items = [];
          this.refresh();
        }
      })
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })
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
