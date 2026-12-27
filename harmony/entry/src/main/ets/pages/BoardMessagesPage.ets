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
import { ACTION_MESSAGE_CREATE, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { Ids } from '../core/ChatCrypto';
import { Page } from '../core/Format';
import { Message, MessageCreate, MessagePatch } from '../core/Format';
import { Format } from '../core/Format';
import {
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
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

@Entry
@Component
struct BoardMessagesPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State status: string = '';
  @State messages: Message[] = [];
  @State selfUid: string = '';
  @State draft: string = '';
  @State draftIsPublic: boolean = true;
  @State sending: boolean = false;

  @State showEdit: boolean = false;
  @State editId: string = '';
  @State editDraft: string = '';
  @State editIsPublic: boolean = true;
  @State savingEdit: boolean = false;
  @State editError: string = '';

  private outboxSub: number = -1;
  private dataSub: number = -1;
  private editSession: number = 0;
  private refreshSeq: number = 0;

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_MESSAGE_CREATE)) {
        this.refresh();
      }
    });
    this.dataSub = DataEvents.on('messages', () => {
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
    if (this.messages.length === 0) {
      this.loading = true;
    }
    try {
      const page = await AppEnv.getInstance().api.get<Page<Message>>(
        '/messages', [new QueryParam('include_private', 'true')]
      );
      if (seq !== this.refreshSeq) {
        return;
      }
      const visible = page.items.filter((item: Message): boolean => !item.is_deleted);
      visible.sort((a: Message, b: Message): number => {
        const ta = Format.parseServerDate(a.created_at) ?? 0;
        const tb = Format.parseServerDate(b.created_at) ?? 0;
        return ta - tb;
      });
      this.messages = visible;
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

  private async send(): Promise<void> {
    const draftAtSend = this.draft;
    const text = draftAtSend.trim();
    if (text.length === 0 || this.sending) {
      return;
    }
    const body: MessageCreate = {
      content: text,
      is_public: this.draftIsPublic,
      tags: []
    };
    const key = Ids.next();
    const scope = AppEnv.getInstance().outbox.captureScope();
    this.sending = true;
    try {
      const created = await AppEnv.getInstance().api.post<Message>('/messages', body, key);
      this.messages = this.messages.concat([created]);
      if (this.draft === draftAtSend) {
        this.draft = '';
      }
      this.status = '已发送';
      DataEvents.emit('messages');
    } catch (sendError) {
      if (sendError instanceof ApiError && sendError.isTransport) {
        if (await AppEnv.getInstance().outbox.enqueue(ACTION_MESSAGE_CREATE, JSON.stringify(body), key, scope)) {
          if (this.draft === draftAtSend) {
            this.draft = '';
          }
          this.status = '已离线暂存，将在恢复网络后自动发送';
        } else {
          this.status = '离线暂存失败，留言未保存，请稍后重试';
        }
      } else {
        this.status = ApiError.describe(sendError as Object);
      }
    } finally {
      this.sending = false;
    }
  }

  private openEdit(message: Message): void {
    this.editSession += 1;
    this.editId = message.msg_id;
    this.editDraft = message.content;
    this.editIsPublic = message.is_public;
    this.editError = '';
    this.savingEdit = false;
    this.showEdit = true;
  }

  private async saveEdit(): Promise<void> {
    const text = this.editDraft.trim();
    if (text.length === 0) {
      this.editError = '留言内容不能为空';
      return;
    }
    let original: Message | null = null;
    for (const item of this.messages) {
      if (item.msg_id === this.editId) {
        original = item;
        break;
      }
    }
    if (original === null) {
      this.showEdit = false;
      return;
    }
    const patch: MessagePatch = {};
    if (text !== original.content) {
      patch.content = text;
    }
    if (this.editIsPublic !== original.is_public) {
      patch.is_public = this.editIsPublic;
    }
    if (patch.content === undefined && patch.is_public === undefined) {
      this.showEdit = false;
      return;
    }
    this.savingEdit = true;
    this.editError = '';
    const session = this.editSession;
    const draftAtSave = this.editDraft;
    const isPublicAtSave = this.editIsPublic;
    try {
      const updated = await AppEnv.getInstance().api.patch<Message>(`/messages/${this.editId}`, patch);
      const next: Message[] = [];
      for (const item of this.messages) {
        next.push(item.msg_id === updated.msg_id ? updated : item);
      }
      this.messages = next;
      if (session === this.editSession) {
        this.status = '保存成功';
        if (this.editDraft === draftAtSave && this.editIsPublic === isPublicAtSave) {
          this.showEdit = false;
        } else {
          toast('已保存，检测到新的修改尚未保存');
        }
      }
      DataEvents.emit('messages');
    } catch (saveError) {
      if (session === this.editSession) {
        this.editError = ApiError.describe(saveError as Object);
      }
    } finally {
      if (session === this.editSession) {
        this.savingEdit = false;
      }
    }
  }

  private remove(message: Message): void {
    confirmDialog('删除留言', '确定删除这条留言吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/messages/${message.msg_id}`);
        this.messages = this.messages.filter((item: Message): boolean => item.msg_id !== message.msg_id);
        this.status = '已删除';
        DataEvents.emit('messages');
      } catch (deleteError) {
        this.status = ApiError.describe(deleteError as Object);
      }
    });
  }

  private authorName(message: Message): string {
    if (message.author_nickname !== null && message.author_nickname !== undefined && message.author_nickname.length > 0) {
      return message.author_nickname;
    }
    if (message.visitor_name !== null && message.visitor_name !== undefined && message.visitor_name.length > 0) {
      return message.visitor_name;
    }
    return '匿名';
  }

  @Builder
  private editSheet() {
    ModalSheet({
      title: '编辑留言',
      onClose: () => {
        if (this.savingEdit) {
          return;
        }
        this.showEdit = false;
        this.editSession += 1;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '留言内容',
          value: this.editDraft,
          placeholder: '写下你的留言…',
          multiline: true,
          minHeight: 110,
          onChange: (value: string) => {
            this.editDraft = value;
          }
        })
        Row() {
          Text('公开留言')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.editIsPublic })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.editIsPublic = isOn;
            })
        }
        .width('100%')
        LoveErrorBanner({ message: this.editError })
        LovePrimaryButton({
          title: '保存',
          loading: this.savingEdit,
          onTap: () => {
            this.saveEdit();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private listArea() {
    if (this.loading) {
      LoveLoadingView()
    } else if (this.error.length > 0 && this.messages.length === 0) {
      LoveErrorView({
        message: this.error,
        onRetry: () => {
          this.refresh();
        }
      })
    } else if (this.messages.length === 0) {
      LoveEmptyState({ icon: 'message', title: '还没有留言', message: '留下第一句话吧。' })
    } else {
      Scroll() {
        Column({ space: 10 }) {
          ForEach(this.messages, (message: Message) => {
            LoveSoftCard() {
              Column({ space: 5 }) {
                Row({ space: 6 }) {
                  Text(this.authorName(message))
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_primary'))
                  if (!message.is_public) {
                    LovePill({ text: '仅彼此', tone: 'lavender' })
                  }
                  Blank()
                  Text(Format.formatDateTime(Format.parseServerDate(message.created_at) ?? Date.now()))
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .width('100%')
                Text(message.content)
                  .fontSize(14)
                  .fontColor($r('app.color.love_text'))
                  .width('100%')
                if (message.author_uid !== null && message.author_uid !== undefined && message.author_uid === this.selfUid) {
                  Row({ space: 14 }) {
                    Text('编辑')
                      .fontSize(12)
                      .fontColor($r('app.color.love_primary'))
                      .onClick(() => {
                        this.openEdit(message);
                      })
                    Text('删除')
                      .fontSize(12)
                      .fontColor($r('app.color.love_rose'))
                      .onClick(() => {
                        this.remove(message);
                      })
                  }
                  .width('100%')
                }
              }
              .width('100%')
            }
          }, (message: Message) => message.msg_id)
        }
        .width('100%')
        .padding(16)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
  }

  build() {
    Stack() {
      Column() {
        PageHeader({ title: '留言板' })
        LoveSuccessBanner({ message: this.status })
          .margin({ left: 16, right: 16 })
        this.listArea()
        Column({ space: 8 }) {
          SegmentTabs({
            labels: ['公开留言', '仅彼此可见'],
            selected: this.draftIsPublic ? 0 : 1,
            onSelect: (index: number) => {
              this.draftIsPublic = index === 0;
            }
          })
          Row({ space: 8 }) {
            TextInput({
              text: this.draft,
              placeholder: this.draftIsPublic ? '写一条公开留言…' : '写一条只有彼此能看到的留言…'
            })
              .fontSize(14)
              .fontColor($r('app.color.love_text'))
              .placeholderColor($r('app.color.love_secondary'))
              .backgroundColor($r('app.color.love_surface'))
              .borderRadius(14)
              .border({ width: 1, color: $r('app.color.love_outline') })
              .height(42)
              .layoutWeight(1)
              .onChange((value: string) => {
                this.draft = value;
              })
            Button(this.sending ? '…' : '发送', { type: ButtonType.Capsule })
              .fontSize(13)
              .fontColor(Color.White)
              .height(40)
              .padding({ left: 16, right: 16 })
              .backgroundColor($r('app.color.love_primary'))
              .enabled(!this.sending && this.draft.trim().length > 0)
              .onClick(() => {
                this.send();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 12 })
        .backgroundColor($r('app.color.love_surface'))
      }
      .width('100%')
      .height('100%')

      if (this.showEdit) {
        this.editSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
