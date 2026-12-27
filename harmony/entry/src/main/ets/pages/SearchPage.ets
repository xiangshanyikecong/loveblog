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
import { AppNav } from '../app/SessionStore';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import {
  AIStatus,
  SearchResponse,
  SearchResultItem,
  SemanticSearchRequest,
  SemanticSearchResponse,
  SemanticSearchResult
} from '../core/Format';
import { ArticleDetailParam } from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
  LoveEmptyState,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSoftCard,
  PageHeader,
  SegmentTabs
} from '../design/Components';

interface SemanticResultView {
  aid: string;
  title: string;
  snippet: string;
  score: string;
}

@Entry
@Component
struct SearchPage {
  @State query: string = '';
  @State mode: number = 0;
  @State aiSupported: boolean = false;
  @State loading: boolean = false;
  @State searched: boolean = false;
  @State error: string = '';
  @State results: SearchResultItem[] = [];
  @State total: number = 0;
  @State semantic: SemanticResultView[] = [];
  @State indexedCount: number = 0;

  private searchSeq: number = 0;

  aboutToAppear(): void {
    this.loadAiStatus();
  }

  async loadAiStatus(): Promise<void> {
    try {
      const status = await AppEnv.getInstance().api.get<AIStatus>('/ai/status');
      this.aiSupported = status.enabled && status.features.includes('semantic_search');
    } catch (error) {
      this.aiSupported = false;
    }
  }

  async search(): Promise<void> {
    const trimmed = this.query.trim();
    if (trimmed.length === 0) {
      return;
    }
    this.searchSeq += 1;
    const seq = this.searchSeq;
    const mode = this.mode;
    this.loading = true;
    this.error = '';
    try {
      if (mode === 1 && this.aiSupported) {
        const body: SemanticSearchRequest = { query: trimmed, top_k: 5 };
        const response = await AppEnv.getInstance().api.post<SemanticSearchResponse>('/ai/article/search', body);
        if (seq !== this.searchSeq) {
          return;
        }
        const mapped: SemanticResultView[] = [];
        for (const item of response.results) {
          mapped.push({
            aid: item.aid,
            title: item.title,
            snippet: item.snippet,
            score: `${Math.round(item.score * 100)}%`
          });
        }
        this.semantic = mapped;
        this.indexedCount = response.indexed_count;
        this.searched = true;
      } else {
        const response = await AppEnv.getInstance().api.get<SearchResponse>('/search', [
          new QueryParam('q', trimmed),
          new QueryParam('page', '1'),
          new QueryParam('page_size', '20')
        ]);
        if (seq !== this.searchSeq) {
          return;
        }
        this.results = response.items;
        this.total = response.total;
        this.searched = true;
      }
    } catch (searchError) {
      if (seq !== this.searchSeq) {
        return;
      }
      if (searchError instanceof ApiError && searchError.kind === 'http' && searchError.status === 503) {
        this.error = '此实例未启用 AI 辅助功能';
      } else {
        this.error = ApiError.describe(searchError as Object);
      }
    } finally {
      if (seq === this.searchSeq) {
        this.loading = false;
      }
    }
  }

  private resetSearch(): void {
    this.searchSeq += 1;
    this.loading = false;
    this.query = '';
    this.searched = false;
    this.results = [];
    this.semantic = [];
    this.total = 0;
    this.indexedCount = 0;
    this.error = '';
  }

  private typeLabel(type: string): string {
    if (type === 'article') return '文章';
    if (type === 'album') return '相册';
    if (type === 'event') return '纪念日';
    if (type === 'moment') return '动态';
    if (type === 'message') return '留言';
    return type;
  }

  private openArticle(aid: string): void {
    const params: ArticleDetailParam = { aid: aid };
    AppNav.push('pages/ArticleDetailPage', params);
  }

  @Builder
  private resultArea() {
    Scroll() {
      Column({ space: 10 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.search();
            }
          })
        } else if (!this.searched) {
          LoveEmptyState({
            icon: 'search',
            title: this.mode === 1 ? '输入关键词，进行语义搜索' : '搜索你们的记录',
            message: this.mode === 1 ? '基于 AI 向量召回相关文章片段。' : '支持文章、相册、纪念日、动态与留言。'
          })
        } else if (this.mode === 1) {
          if (this.semantic.length === 0) {
            LoveEmptyState({ icon: 'search', title: '没有找到相关内容', message: '换个说法再试试。' })
          } else {
            Text(`AI 索引文章数：${this.indexedCount}`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
              .width('100%')
            ForEach(this.semantic, (item: SemanticResultView) => {
              Column() {
                LoveSoftCard() {
                Column({ space: 5 }) {
                  Row({ space: 6 }) {
                    Text(item.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .layoutWeight(1)
                    LovePill({ text: item.score, tone: 'mint' })
                  }
                  .width('100%')
                  Text(item.snippet)
                    .fontSize(13)
                    .fontColor($r('app.color.love_secondary'))
                    .maxLines(3)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                }
              }
              .width('100%')
              .onClick(() => {
                this.openArticle(item.aid);
              })
            }, (item: SemanticResultView) => item.aid)
          }
        } else if (this.results.length === 0) {
          LoveEmptyState({ icon: 'search', title: '没有找到相关内容', message: '换个关键词再试试。' })
        } else {
          Text(`共找到 ${this.total} 条结果`)
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
          ForEach(this.results, (item: SearchResultItem) => {
            Column() {
              LoveSoftCard() {
              Column({ space: 5 }) {
                Row({ space: 6 }) {
                  LovePill({ text: this.typeLabel(item.type), tone: 'lavender' })
                  Text(item.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (item.is_encrypted) {
                    LovePill({ text: '', icon: 'lock', tone: 'rose' })
                  }
                }
                .width('100%')
                Text(item.snippet)
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${item.author_nickname ?? ''} · ${Format.formatDate(Format.parseServerDate(item.date) ?? Date.now())}`)
                  .fontSize(11)
                  .fontColor($r('app.color.love_secondary'))
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }
            }
            .width('100%')
            .onClick(() => {
              if (item.type === 'article') {
                this.openArticle(item.id);
              }
            })
          }, (item: SearchResultItem) => `${item.type}-${item.id}`)
        }
      }
      .width('100%')
      .padding(16)
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
  }

  build() {
    Column() {
      PageHeader({ title: '搜索' })
      Row({ space: 8 }) {
        TextInput({ text: this.query, placeholder: '搜索文章、相册、纪念日、动态、留言' })
          .fontSize(14)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_surface'))
          .borderRadius(14)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .height(44)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.query = value;
          })
        if (this.query.length > 0) {
          Stack() {
            AppIcon({ name: 'close', iconSize: 14, color: $r('app.color.love_secondary'), strokeWidth: 2.1 })
          }
          .width(30)
          .height(40)
          .accessibilityText('清空搜索')
          .onClick(() => {
            this.resetSearch();
          })
        }
        Button('搜索', { type: ButtonType.Capsule })
          .fontSize(14)
          .fontColor(Color.White)
          .height(40)
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.love_primary'))
          .onClick(() => {
            this.search();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 8 })

      if (this.aiSupported) {
        SegmentTabs({
          labels: ['关键词', '语义搜索'],
          selected: this.mode,
          onSelect: (index: number) => {
            if (index === this.mode) {
              return;
            }
            this.mode = index;
            this.error = '';
            this.searchSeq += 1;
            this.loading = false;
            if (this.searched) {
              this.search();
            }
          }
        })
          .margin({ left: 16, right: 16, bottom: 4 })
      }
      this.resultArea()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
