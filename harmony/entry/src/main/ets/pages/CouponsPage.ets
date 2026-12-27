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
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import {
  Coupon,
  CouponCreate,
  CouponList
} from '../core/Format';
import { Format } from '../core/Format';
import { optionalTrim } from '../core/Format';
import {
  LoveFab,
  IconBadge,
  hasIcon,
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
import { confirmDialog } from '../design/Components';

@Entry
@Component
struct CouponsPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State items: Coupon[] = [];
  @State activeCount: number = 0;
  @State redeemedCount: number = 0;
  @State box: number = 0;

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State descriptionDraft: string = '';
  @State iconDraft: string = '';
  @State formError: string = '';
  @State saving: boolean = false;

  private refreshSeq: number = 0;
  private draftSession: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  private boxValue(box: number): string {
    if (box === 1) return 'sent';
    if (box === 2) return 'received';
    return 'all';
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    const box = this.box;
    const boxParam = this.boxValue(box);
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const list = await AppEnv.getInstance().api.get<CouponList>(
        '/cottage/coupons', [new QueryParam('box', boxParam)]
      );
      if (seq !== this.refreshSeq || box !== this.box) {
        return;
      }
      this.items = list.items;
      this.activeCount = list.active;
      this.redeemedCount = list.redeemed;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.refreshSeq || box !== this.box) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.refreshSeq && box === this.box) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private openEditor(coupon: Coupon | null): void {
    this.draftSession += 1;
    this.formError = '';
    this.saving = false;
    if (coupon === null) {
      this.editingId = '';
      this.titleDraft = '';
      this.descriptionDraft = '';
      this.iconDraft = '';
    } else {
      this.editingId = coupon.cpid;
      this.titleDraft = coupon.title;
      this.descriptionDraft = coupon.description ?? '';
      this.iconDraft = coupon.icon ?? '';
    }
    this.showEditor = true;
  }

  private async save(): Promise<void> {
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.formError = '请输入兑换券标题';
      return;
    }
    const icon = this.iconDraft.trim();
    const body: CouponCreate = {
      title: title,
      description: optionalTrim(this.descriptionDraft),
      icon: icon.length > 0 ? icon.slice(0, 16) : null
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<Coupon>(`/cottage/coupons/${editingId}`, body);
      } else {
        await AppEnv.getInstance().api.post<Coupon>('/cottage/coupons', body);
      }
      if (session === this.draftSession) {
        this.message = editingId.length > 0 ? '兑换券已更新' : '兑换券已创建';
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('coupons');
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

  private redeem(coupon: Coupon): void {
    confirmDialog('兑换券', `确定兑换「${coupon.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.post<Coupon>(`/cottage/coupons/${coupon.cpid}/redeem`);
        this.message = '兑换成功';
        await this.refresh();
        DataEvents.emit('coupons');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private remove(coupon: Coupon): void {
    confirmDialog('删除兑换券', `确定删除「${coupon.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/coupons/${coupon.cpid}`);
        this.message = '兑换券已删除';
        await this.refresh();
        DataEvents.emit('coupons');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑兑换券' : '新建兑换券',
      onClose: () => {
        if (this.saving) {
          return;
        }
        this.draftSession += 1;
        this.showEditor = false;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '标题',
          value: this.titleDraft,
          placeholder: '例如：一次按摩券',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '说明（可选）',
          value: this.descriptionDraft,
          placeholder: '使用方式或有效期…',
          multiline: true,
          minHeight: 84,
          onChange: (value: string) => {
            this.descriptionDraft = value;
          }
        })
        LoveTextField({
          label: '图标（可选）',
          value: this.iconDraft,
          placeholder: '输入 emoji，例如 🎁（留空使用默认图标）',
          onChange: (value: string) => {
            this.iconDraft = value;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '创建',
          loading: this.saving,
          onTap: () => {
            this.save();
          }
        })
      }
      .width('100%')
    }
  }

  private couponIcon(coupon: Coupon): string {
    if (coupon.icon !== null && coupon.icon !== undefined && coupon.icon.trim().length > 0) {
      return coupon.icon.trim();
    }
    return '🎁';
  }

  @Builder
  private couponCard(coupon: Coupon) {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          if (hasIcon(this.couponIcon(coupon))) {
            IconBadge({
              name: this.couponIcon(coupon),
              tone: 'peach',
              boxSize: 44,
              iconSize: 22
            })
          } else {
            Stack() {
              Text(this.couponIcon(coupon))
                .fontSize(24)
            }
            .width(44)
            .height(44)
            .alignContent(Alignment.Center)
            .backgroundColor($r('app.color.love_surface_muted'))
            .borderRadius(14)
          }
          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Text(coupon.title)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
                .layoutWeight(1)
              LovePill({
                text: coupon.status === 'redeemed' ? '已兑换' : '可使用',
                tone: coupon.status === 'redeemed' ? 'secondary' : 'mint'
              })
            }
            .width('100%')
            Text(`来自 ${coupon.author_nickname}`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .onClick(() => {
            if (coupon.is_mine && coupon.status !== 'redeemed') {
              this.openEditor(coupon);
            }
          })
        }
        .width('100%')
        if (coupon.description !== null && coupon.description !== undefined && coupon.description.length > 0) {
          Text(coupon.description)
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        Row({ space: 8 }) {
          if (coupon.status === 'redeemed') {
            Text(`${coupon.redeemed_by_nickname ?? '对方'} 兑换于 ${Format.formatDateTime(Format.parseServerDate(coupon.redeemed_at ?? coupon.created_at) ?? Date.now())}`)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
              .layoutWeight(1)
          } else {
            Text(`创建于 ${Format.formatDate(Format.parseServerDate(coupon.created_at) ?? Date.now())}`)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
              .layoutWeight(1)
          }
          if (!coupon.is_mine && coupon.status !== 'redeemed') {
            Text('兑换')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_primary'))
              .padding(6)
              .onClick(() => {
                this.redeem(coupon);
              })
          }
          Text('删除')
            .fontSize(12)
            .fontColor($r('app.color.love_rose'))
            .padding(6)
            .onClick(() => {
              this.remove(coupon);
            })
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        Row({ space: 8 }) {
          LovePill({ text: `可使用 ${this.activeCount}`, tone: 'mint' })
          LovePill({ text: `已兑换 ${this.redeemedCount}`, tone: 'secondary' })
        }
        .width('100%')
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
          LoveEmptyState({ icon: 'ticket', title: '还没有兑换券', message: '写一张心愿券送给对方吧。' })
        } else {
          ForEach(this.items, (coupon: Coupon) => {
            this.couponCard(coupon)
          }, (coupon: Coupon) => coupon.cpid)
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
        PageHeader({ title: '兑换券' })
        SegmentTabs({
          labels: ['全部', '我发出的', '我收到的'],
          selected: this.box,
          onSelect: (index: number) => {
            this.box = index;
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

      LoveFab({
        title: '新建兑换券',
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
