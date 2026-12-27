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
import { ACTION_WISH_CREATE, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { Ids } from '../core/ChatCrypto';
import {
  Wish,
  WishCreate,
  WishList
} from '../core/Format';
import { optionalTrim } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

@Entry
@Component
struct WishesPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: Wish[] = [];
  @State pending: number = 0;
  @State completed: number = 0;

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State noteDraft: string = '';
  @State categoryDraft: string = '';
  @State formError: string = '';
  @State saving: boolean = false;

  private outboxSub: number = -1;
  private refreshSeq: number = 0;
  private draftSession: number = 0;
  private pendingKey: string = '';
  private pendingBody: string = '';

  aboutToAppear(): void {
    this.refresh();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_WISH_CREATE)) {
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

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const list = await AppEnv.getInstance().api.get<WishList>('/cottage/wishes');
      if (seq !== this.refreshSeq) {
        return;
      }
      this.items = list.items;
      this.pending = list.pending;
      this.completed = list.completed;
      this.error = '';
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

  private openEditor(wish: Wish | null): void {
    this.draftSession += 1;
    this.pendingKey = '';
    this.pendingBody = '';
    this.formError = '';
    this.saving = false;
    if (wish === null) {
      this.editingId = '';
      this.titleDraft = '';
      this.noteDraft = '';
      this.categoryDraft = '';
    } else {
      this.editingId = wish.wid;
      this.titleDraft = wish.title;
      this.noteDraft = wish.description ?? '';
      this.categoryDraft = wish.category ?? '';
    }
    this.showEditor = true;
  }

  private async save(): Promise<void> {
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.formError = '请输入心愿标题';
      return;
    }
    let priority = 0;
    for (const item of this.items) {
      if (item.wid === this.editingId) {
        priority = item.priority;
      }
    }
    const body: WishCreate = {
      title: title,
      description: optionalTrim(this.noteDraft),
      category: optionalTrim(this.categoryDraft),
      priority: priority
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    const scope = AppEnv.getInstance().outbox.captureScope();
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<Wish>(`/cottage/wishes/${editingId}`, body);
        if (session === this.draftSession) {
          this.message = '心愿已更新';
        }
      } else {
        const bodyJson = JSON.stringify(body);
        let key = this.pendingKey;
        if (key.length === 0 || this.pendingBody !== bodyJson) {
          key = Ids.next();
          this.pendingKey = key;
          this.pendingBody = bodyJson;
        }
        try {
          await AppEnv.getInstance().api.post<Wish>('/cottage/wishes', body, key);
          if (session === this.draftSession) {
            this.pendingKey = '';
            this.pendingBody = '';
            this.message = '心愿已添加';
          }
        } catch (innerError) {
          if (innerError instanceof ApiError && innerError.isTransport) {
            if (await AppEnv.getInstance().outbox.enqueue(ACTION_WISH_CREATE, bodyJson, key, scope)) {
              if (session === this.draftSession) {
                this.pendingKey = '';
                this.pendingBody = '';
                this.message = '已离线暂存，将在恢复网络后自动同步';
              }
            } else {
              if (session === this.draftSession) {
                this.formError = '离线暂存失败，心愿未保存，请稍后重试';
              }
              return;
            }
          } else {
            if (session === this.draftSession) {
              this.formError = ApiError.describe(innerError as Object);
            }
            return;
          }
        }
      }
      if (session === this.draftSession) {
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('wishes');
    } catch (saveError) {
      if (session === this.draftSession) {
        this.formError = ApiError.describe(saveError as Object);
      }
    } finally {
      if (session === this.draftSession) {
        this.saving = false;
      }
    }
  }

  private async toggle(wish: Wish): Promise<void> {
    try {
      const action = wish.status === 'completed' ? 'reopen' : 'complete';
      await AppEnv.getInstance().api.post<Wish>(`/cottage/wishes/${wish.wid}/${action}`);
      await this.refresh();
      DataEvents.emit('wishes');
    } catch (toggleError) {
      this.message = ApiError.describe(toggleError as Object);
    }
  }

  private remove(wish: Wish): void {
    confirmDialog('删除心愿', `确定删除「${wish.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/wishes/${wish.wid}`);
        this.message = '已删除';
        await this.refresh();
        DataEvents.emit('wishes');
      } catch (deleteError) {
        this.message = ApiError.describe(deleteError as Object);
      }
    });
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑心愿' : '新心愿',
      onClose: () => {
        this.draftSession += 1;
        this.saving = false;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '心愿标题',
          value: this.titleDraft,
          placeholder: '例如：一起去看一次海',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '备注（可选）',
          value: this.noteDraft,
          placeholder: '补充一些细节…',
          multiline: true,
          minHeight: 80,
          onChange: (value: string) => {
            this.noteDraft = value;
          }
        })
        LoveTextField({
          label: '分类（可选）',
          value: this.categoryDraft,
          placeholder: '旅行、美食、生活…',
          onChange: (value: string) => {
            this.categoryDraft = value;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '添加心愿',
          loading: this.saving,
          onTap: () => {
            this.save();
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
          LoveEmptyState({ icon: 'heart', title: '心愿单还是空的', message: '把想一起做的事写下来，一件件实现。' })
        } else {
          Text(`待完成 ${this.pending} · 已完成 ${this.completed}`)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
          ForEach(this.items, (wish: Wish) => {
            LoveSoftCard() {
              Row({ space: 10 }) {
                Stack() {
                  AppIcon({
                    name: wish.status === 'completed' ? 'check-circle' : 'circle',
                    iconSize: 22,
                    color: wish.status === 'completed' ? $r('app.color.love_mint') : $r('app.color.love_secondary'),
                    strokeWidth: 1.9
                  })
                }
                .width(30)
                .height(30)
                .accessibilityText('切换心愿完成状态')
                .onClick(() => {
                  this.toggle(wish);
                })
                Column({ space: 4 }) {
                  Text(wish.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                    .decoration({
                      type: wish.status === 'completed' ? TextDecorationType.LineThrough : TextDecorationType.None
                    })
                  if (wish.description !== null && wish.description !== undefined && wish.description.length > 0) {
                    Text(wish.description)
                      .fontSize(13)
                      .fontColor($r('app.color.love_secondary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  Row({ space: 6 }) {
                    if (wish.category !== null && wish.category !== undefined && wish.category.length > 0) {
                      LovePill({ text: `#${wish.category}`, tone: 'lavender' })
                    }
                    if (wish.status === 'completed') {
                      LovePill({
                        text: wish.completed_by_nickname !== null && wish.completed_by_nickname !== undefined
                          ? `${wish.completed_by_nickname} 完成` : '已完成',
                        tone: 'mint'
                      })
                    }
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.openEditor(wish);
                })
                Text('删除')
                  .fontSize(12)
                  .fontColor($r('app.color.love_rose'))
                  .onClick(() => {
                    this.remove(wish);
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }
          }, (wish: Wish) => wish.wid)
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
        PageHeader({ title: '心愿单' })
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
        title: '新心愿',
        onTap: () => {
          this.openEditor(null);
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
