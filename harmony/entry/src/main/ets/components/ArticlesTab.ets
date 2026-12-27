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
import { QueryParam } from '../net/ApiClient';
import { ArticleSummary, Page } from '../core/Format';
import { ArticleDetailParam } from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveImage,
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSoftCard,
  TopBar
} from '../design/Components';

@Component
export struct ArticlesTab {
  @State loading: boolean = true;
  @State error: string = '';
  @State refreshing: boolean = false;
  @State articles: ArticleSummary[] = [];

  private dataSub: number = -1;
  private requestSeq: number = 0;

  aboutToAppear(): void {
    this.refresh();
    this.dataSub = DataEvents.on('articles', () => {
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
    if (this.articles.length === 0) {
      this.loading = true;
    }
    try {
      const page = await AppEnv.getInstance().api.get<Page<ArticleSummary>>(
        '/articles', [new QueryParam('only_published', 'false')]
      );
      if (seq !== this.requestSeq) {
        return;
      }
      this.articles = page.items;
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

  private openDetail(aid: string): void {
    const params: ArticleDetailParam = { aid: aid };
    AppNav.push('pages/ArticleDetailPage', params);
  }

  @Builder
  private listBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.articles.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.articles.length === 0) {
          LoveEmptyState({
            icon: 'book-open',
            title: '还没有文章',
            message: '写下第一篇日记，记录你们的故事。'
          })
        } else {
          ForEach(this.articles, (article: ArticleSummary) => {
            Column() {
              LoveSoftCard() {
              Row({ space: 12 }) {
                if (article.cover_url !== null && article.cover_url !== undefined && article.cover_url.length > 0) {
                  LoveImage({ path: article.cover_url, imageRadius: 14 })
                    .width(72)
                    .height(72)
                } else {
                  Column() {
                    AppIcon({ name: 'book-open', iconSize: 30, color: Color.White, strokeWidth: 1.7 })
                  }
                  .width(72)
                  .height(72)
                  .justifyContent(FlexAlign.Center)
                  .borderRadius(14)
                  .linearGradient({
                    angle: 135,
                    colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
                  })
                }

                Column({ space: 5 }) {
                  Row({ space: 6 }) {
                    Text(article.title)
                      .fontSize(16)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    LovePill({
                      text: article.status === 'Published' ? '已发布' : '草稿',
                      tone: article.status === 'Published' ? 'mint' : 'secondary'
                    })
                  }
                  .width('100%')

                  if (article.is_encrypted || article.is_co_created || article.partner_can_edit) {
                    Row({ space: 4 }) {
                      if (article.is_encrypted) {
                        LovePill({ text: '加密', icon: 'lock', tone: 'rose' })
                      }
                      if (article.is_co_created) {
                        LovePill({ text: '共同创作', tone: 'lavender' })
                      }
                      if (article.partner_can_edit) {
                        LovePill({ text: '可共编', tone: 'peach' })
                      }
                    }
                  }
                  if (article.excerpt !== null && article.excerpt !== undefined && article.excerpt.length > 0) {
                    Text(article.excerpt)
                      .fontSize(13)
                      .fontColor($r('app.color.love_secondary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  Text(`${article.author_nickname} · ${Format.formatDate(Format.parseServerDate(article.created_at) ?? Date.now())}`)
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                  if (article.tags.length > 0) {
                    Text(article.tags.map((tag: string): string => `#${tag}`).join('  '))
                      .fontSize(11)
                      .fontColor($r('app.color.love_lavender'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)
              }
            }
            .width('100%')
            .onClick(() => {
              this.openDetail(article.aid);
            })
          }, (article: ArticleSummary) => article.aid)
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
        TopBar({ title: '文章' })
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

      LoveFab({
        title: '写文章',
        onTap: () => {
          AppNav.push('pages/ArticleEditorPage');
          }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
