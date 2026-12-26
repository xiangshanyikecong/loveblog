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
import { ArticleDetail, ContentVersion, ContentVersionList } from '../core/Models';
import { ArticleVersionsParam } from '../core/Models';
import { Format } from '../core/Format';
import {
  LoveEmptyState,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSoftCard,
  PageHeader
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

@Entry
@Component
struct ArticleVersionsPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State versions: ContentVersion[] = [];
  @State working: boolean = false;

  private aid: string = '';

  aboutToAppear(): void {
    const raw = AppNav.params();
    if (raw !== null) {
      const params = raw as ArticleVersionsParam;
      this.aid = params.aid;
    }
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const list = await AppEnv.getInstance().api.get<ContentVersionList>(`/articles/${this.aid}/versions`);
      this.versions = list.items;
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private rollback(version: ContentVersion): void {
    if (this.working) {
      return;
    }
    confirmDialog('回滚版本', `确定回滚到版本 v${version.version} 吗？当前内容会保存为历史版本。`, async () => {
      this.working = true;
      try {
        await AppEnv.getInstance().api.post<ArticleDetail>(
          `/articles/${this.aid}/versions/${version.version}/rollback`
        );
        DataEvents.emit('articles');
        toast('已回滚');
        AppNav.back();
      } catch (rollbackError) {
        toast(ApiError.describe(rollbackError as Object));
      } finally {
        this.working = false;
      }
    });
  }

  build() {
    Column() {
      PageHeader({ title: '版本历史' })
      if (this.loading) {
        LoveLoadingView()
      } else if (this.error.length > 0 && this.versions.length === 0) {
        LoveErrorView({
          message: this.error,
          onRetry: () => {
            this.load();
          }
        })
      } else if (this.versions.length === 0) {
        LoveEmptyState({ icon: '🕘', title: '暂无历史版本', message: '保存文章后会自动生成版本记录。' })
      } else {
        Scroll() {
          Column({ space: 12 }) {
            ForEach(this.versions, (version: ContentVersion) => {
              LoveSoftCard() {
                Column({ space: 6 }) {
                  Row({ space: 6 }) {
                    LovePill({ text: `v${version.version}`, tone: 'lavender' })
                    Text(version.title ?? '（无标题）')
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                  .width('100%')
                  if (version.note !== null && version.note !== undefined && version.note.length > 0) {
                    Text(version.note)
                      .fontSize(13)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  Row({ space: 8 }) {
                    Text(`${version.actor_nickname ?? '系统'} · ${Format.formatDateTime(Format.parseServerDate(version.created_at) ?? Date.now())}`)
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                      .layoutWeight(1)
                    Text('回滚到此版本')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                      .onClick(() => {
                        this.rollback(version);
                      })
                  }
                  .width('100%')
                }
                .width('100%')
              }
            }, (version: ContentVersion) => version.vid)
          }
          .width('100%')
          .padding(16)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
