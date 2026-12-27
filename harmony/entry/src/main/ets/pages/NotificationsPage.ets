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
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { AppNotification, NotificationList, ReadAllResult } from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveEmptyState,
  LoveErrorView,
  LoveLoadingView,
  LoveSoftCard,
  PageHeader
} from '../design/Components';

@Entry
@Component
struct NotificationsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State items: AppNotification[] = [];
  @State unreadCount: number = 0;

  private pendingReadIds: Set<string> = new Set<string>();

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const list = await AppEnv.getInstance().api.get<NotificationList>(
        '/notifications', [new QueryParam('limit', '50')]
      );
      this.items = list.items;
      this.unreadCount = list.unread_count;
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  async markRead(item: AppNotification): Promise<void> {
    if (item.is_read || this.pendingReadIds.has(item.nid)) {
      return;
    }
    this.pendingReadIds.add(item.nid);
    try {
      const updated = await AppEnv.getInstance().api.post<AppNotification>(`/notifications/${item.nid}/read`);
      let wasUnread = false;
      const next: AppNotification[] = [];
      for (const current of this.items) {
        if (current.nid === updated.nid) {
          if (!current.is_read) {
            wasUnread = true;
          }
          next.push(updated);
        } else {
          next.push(current);
        }
      }
      this.items = next;
      if (wasUnread) {
        this.unreadCount = Math.max(0, this.unreadCount - 1);
      }
    } catch (error) {
      // Read-state sync is best effort.
    } finally {
      this.pendingReadIds.delete(item.nid);
    }
  }

  async markAllRead(): Promise<void> {
    try {
      await AppEnv.getInstance().api.post<ReadAllResult>('/notifications/read-all');
      await this.refresh();
    } catch (error) {
      this.error = ApiError.describe(error as Object);
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 10 }) {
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
          LoveEmptyState({ icon: 'bell', title: '暂无通知', message: '新的互动与提醒会出现在这里。' })
        } else {
          Row() {
            Text(`未读 ${this.unreadCount}`)
              .fontSize(12)
              .fontColor(this.unreadCount > 0 ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
              .layoutWeight(1)
            if (this.unreadCount > 0) {
              Text('全部已读')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_primary'))
                .onClick(() => {
                  this.markAllRead();
                })
            }
          }
          .width('100%')
          .padding({ left: 4, right: 4 })

          ForEach(this.items, (item: AppNotification) => {
            Column() {
              LoveSoftCard() {
              Row({ space: 10 }) {
                Column({ space: 4 }) {
                  Text(item.title)
                    .fontSize(15)
                    .fontWeight(item.is_read ? FontWeight.Regular : FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .width('100%')
                  if (item.body !== null && item.body !== undefined && item.body.length > 0) {
                    Text(item.body)
                      .fontSize(13)
                      .fontColor($r('app.color.love_secondary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                  Text(Format.formatDateTime(Format.parseServerDate(item.created_at) ?? Date.now()))
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (!item.is_read) {
                  Column()
                    .width(8)
                    .height(8)
                    .borderRadius(4)
                    .backgroundColor($r('app.color.love_rose'))
                }
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)
              }
            }
            .width('100%')
            .onClick(() => {
              this.markRead(item);
            })
          }, (item: AppNotification) => item.nid)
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
      PageHeader({ title: '通知' })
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
