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
  CategoryBreakdown,
  LedgerBalance,
  LedgerEntry,
  LedgerPageResponse,
  LedgerSummary,
  LedgerUpsert,
  PayerBreakdown
} from '../core/Format';
import { Format } from '../core/Format';
import { dateToYmd, formatYuan, optionalTrim, parseYuanToCents, ymdToDate } from '../core/Format';
import {
  AppIcon,
  LoveFab,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { confirmDialog } from '../design/Components';

const CATEGORY_KEYS: string[] = ['food', 'transport', 'shopping', 'entertainment', 'housing', 'other'];
const CATEGORY_LABELS: string[] = ['餐饮', '交通', '购物', '娱乐', '居住', '其他'];

@Entry
@Component
struct LedgerPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State loadingMore: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State monthKey: string = Format.currentMonthKey();
  @State summary: LedgerSummary | null = null;
  @State entries: LedgerEntry[] = [];
  @State page: number = 1;
  @State hasNext: boolean = false;
  @State selfUid: string = '';

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State amountDraft: string = '';
  @State noteDraft: string = '';
  @State categoryIndex: number = -1;
  @State payerIndex: number = 0;
  @State splitIndex: number = 0;
  @State spentDate: Date = new Date();
  @State formError: string = '';
  @State saving: boolean = false;

  private refreshRequestId: number = 0;
  private loadMoreRequestId: number = 0;
  private draftSession: number = 0;
  private originalCategory: string | null = null;
  private categoryModified: boolean = false;

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
  }

  private async fetchPage(page: number, monthKey: string): Promise<LedgerPageResponse> {
    return AppEnv.getInstance().api.get<LedgerPageResponse>('/cottage/ledger', [
      new QueryParam('month', monthKey),
      new QueryParam('page', `${page}`),
      new QueryParam('page_size', '30')
    ]);
  }

  async refresh(): Promise<void> {
    const monthKey = this.monthKey;
    this.refreshRequestId += 1;
    const requestId = this.refreshRequestId;
    this.loadMoreRequestId += 1;
    this.loadingMore = false;
    if (this.entries.length === 0) {
      this.loading = true;
    }
    try {
      const summary = await AppEnv.getInstance().api.get<LedgerSummary>(
        '/cottage/ledger/summary', [new QueryParam('month', monthKey)]
      );
      if (requestId !== this.refreshRequestId || monthKey !== this.monthKey) {
        return;
      }
      const first = await this.fetchPage(1, monthKey);
      if (requestId !== this.refreshRequestId || monthKey !== this.monthKey) {
        return;
      }
      this.summary = summary;
      this.entries = first.items;
      this.page = first.page;
      this.hasNext = first.has_next;
      this.error = '';
    } catch (loadError) {
      if (requestId === this.refreshRequestId && monthKey === this.monthKey) {
        this.error = ApiError.describe(loadError as Object);
      }
    } finally {
      if (requestId === this.refreshRequestId && monthKey === this.monthKey) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  async loadMore(): Promise<void> {
    if (this.loadingMore || !this.hasNext) {
      return;
    }
    const monthKey = this.monthKey;
    const requestedPage = this.page + 1;
    const refreshId = this.refreshRequestId;
    this.loadMoreRequestId += 1;
    const requestId = this.loadMoreRequestId;
    this.loadingMore = true;
    try {
      const next = await this.fetchPage(requestedPage, monthKey);
      if (monthKey !== this.monthKey || refreshId !== this.refreshRequestId ||
        requestId !== this.loadMoreRequestId) {
        return;
      }
      const merged = this.entries.slice();
      for (const entry of next.items) {
        if (!merged.some((known: LedgerEntry): boolean => known.leid === entry.leid)) {
          merged.push(entry);
        }
      }
      this.entries = merged;
      this.page = next.page;
      this.hasNext = next.has_next;
    } catch (loadError) {
      if (monthKey === this.monthKey && refreshId === this.refreshRequestId &&
        requestId === this.loadMoreRequestId) {
        this.message = ApiError.describe(loadError as Object);
      }
    } finally {
      if (requestId === this.loadMoreRequestId) {
        this.loadingMore = false;
      }
    }
  }

  private shiftMonth(delta: number): void {
    const parts = this.monthKey.split('-');
    if (parts.length !== 2) {
      return;
    }
    const date = new Date(Number(parts[0]), Number(parts[1]) - 1 + delta, 1);
    this.monthKey = Format.currentMonthKey(date.getTime());
    this.entries = [];
    this.summary = null;
    this.page = 1;
    this.hasNext = false;
    this.loadingMore = false;
    this.refresh();
  }

  private openEditor(entry: LedgerEntry | null): void {
    this.draftSession += 1;
    this.formError = '';
    this.saving = false;
    this.categoryModified = false;
    if (entry === null) {
      this.editingId = '';
      this.titleDraft = '';
      this.amountDraft = '';
      this.noteDraft = '';
      this.categoryIndex = -1;
      this.originalCategory = null;
      this.payerIndex = 0;
      this.splitIndex = 0;
      this.spentDate = ymdToDate(Format.todayString());
    } else {
      this.editingId = entry.leid;
      this.titleDraft = entry.title;
      this.amountDraft = formatYuan(entry.amount_cents);
      this.noteDraft = entry.note ?? '';
      this.originalCategory = entry.category !== null && entry.category !== undefined ? entry.category : null;
      this.categoryIndex = this.originalCategory !== null
        ? CATEGORY_KEYS.indexOf(this.originalCategory) : -1;
      this.payerIndex = entry.payer_uid === this.selfUid ? 0 : 1;
      this.splitIndex = entry.split_type === 'treat' ? 1 : (entry.split_type === 'owed_full' ? 2 : 0);
      this.spentDate = ymdToDate(entry.spent_on);
    }
    this.showEditor = true;
  }

  private categoryLabel(key: string | null | undefined): string {
    if (key === null || key === undefined || key.length === 0) {
      return '';
    }
    const index = CATEGORY_KEYS.indexOf(key);
    return index >= 0 ? CATEGORY_LABELS[index] : key;
  }

  private splitLabel(split: string): string {
    if (split === 'treat') return '请客';
    if (split === 'owed_full') return '全额记账';
    return 'AA';
  }

  private async save(): Promise<void> {
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.formError = '请输入账目名称';
      return;
    }
    const cents = parseYuanToCents(this.amountDraft);
    if (cents === null) {
      this.formError = '请输入大于 0 且不超过 10,000,000 的金额（最多两位小数）';
      return;
    }
    let category: string | null = null;
    if (!this.categoryModified) {
      category = this.originalCategory;
    } else if (this.categoryIndex >= 0 && this.categoryIndex < CATEGORY_KEYS.length) {
      category = CATEGORY_KEYS[this.categoryIndex];
    }
    const body: LedgerUpsert = {
      title: title,
      amount_cents: cents,
      note: optionalTrim(this.noteDraft),
      category: category,
      payer: this.payerIndex === 1 ? 'partner' : 'me',
      split_type: this.splitIndex === 1 ? 'treat' : (this.splitIndex === 2 ? 'owed_full' : 'aa'),
      spent_on: dateToYmd(this.spentDate)
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<LedgerEntry>(`/cottage/ledger/${editingId}`, body);
      } else {
        await AppEnv.getInstance().api.post<LedgerEntry>('/cottage/ledger', body);
      }
      if (session === this.draftSession) {
        this.message = editingId.length > 0 ? '账目已更新' : '账目已添加';
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('ledger');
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

  private remove(entry: LedgerEntry): void {
    confirmDialog('删除账目', `确定删除「${entry.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/ledger/${entry.leid}`);
        this.message = '账目已删除';
        await this.refresh();
        DataEvents.emit('ledger');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private balanceText(balance: LedgerBalance): string {
    if (balance.settled) {
      return '本期已结清';
    }
    return `${balance.debtor_nickname ?? '一方'} 欠 ${balance.creditor_nickname ?? '另一方'} ¥${formatYuan(balance.amount_cents)}`;
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑账目' : '记一笔',
      sheetHeight: '92%',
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
          label: '名称',
          value: this.titleDraft,
          placeholder: '例如：周末晚餐',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '金额（元）',
          value: this.amountDraft,
          placeholder: '0.00',
          onChange: (value: string) => {
            this.amountDraft = value;
          }
        })
        Text('分类')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(CATEGORY_KEYS, (key: string, index: number) => {
            Text(CATEGORY_LABELS[index])
              .fontSize(13)
              .fontColor(this.categoryIndex === index ? $r('app.color.love_on_primary') : $r('app.color.love_secondary'))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ right: 8, bottom: 8 })
              .backgroundColor(this.categoryIndex === index ? $r('app.color.love_primary') : $r('app.color.love_surface'))
              .border({ width: 1, color: $r('app.color.love_outline') })
              .borderRadius(16)
              .onClick(() => {
                this.categoryModified = true;
                this.categoryIndex = this.categoryIndex === index ? -1 : index;
              })
          }, (key: string) => key)
        }
        .width('100%')
        Text('付款人')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        SegmentTabs({
          labels: ['我', 'Ta'],
          selected: this.payerIndex,
          onSelect: (index: number) => {
            this.payerIndex = index;
          }
        })
        Text('分摊方式')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        SegmentTabs({
          labels: ['AA', '请客', '全额记账'],
          selected: this.splitIndex,
          onSelect: (index: number) => {
            this.splitIndex = index;
          }
        })
        Text(`消费日期：${dateToYmd(this.spentDate)}`)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(2020, 0, 1),
          end: new Date(2050, 11, 31),
          selected: this.spentDate
        })
          .onDateChange((value: Date) => {
            this.spentDate = value;
          })
        LoveTextField({
          label: '备注（可选）',
          value: this.noteDraft,
          placeholder: '补充说明…',
          onChange: (value: string) => {
            this.noteDraft = value;
          }
        })
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '添加账目',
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
  private summaryCard(summary: LedgerSummary) {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row() {
          Text(`本月支出 ¥${formatYuan(summary.total_spent_cents)}`)
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          LovePill({ text: `${summary.entry_count} 笔`, tone: 'lavender' })
        }
        .width('100%')
        ForEach(summary.by_payer, (item: PayerBreakdown) => {
          Row() {
            Text(`${item.nickname} 支付`)
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            Blank()
            Text(`¥${formatYuan(item.paid_cents)}`)
              .fontSize(12)
              .fontColor($r('app.color.love_text'))
          }
          .width('100%')
        }, (item: PayerBreakdown) => item.uid)
        ForEach(summary.by_category, (item: CategoryBreakdown) => {
          Row() {
            Text(this.categoryLabel(item.category))
              .fontSize(12)
              .fontColor($r('app.color.love_secondary'))
            Blank()
            Text(`¥${formatYuan(item.amount_cents)}`)
              .fontSize(12)
              .fontColor($r('app.color.love_text'))
          }
          .width('100%')
        }, (item: CategoryBreakdown) => item.category)
        Row() {
          Text(this.balanceText(summary.balance))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(summary.balance.settled ? $r('app.color.love_mint') : $r('app.color.love_rose'))
            .layoutWeight(1)
        }
        .width('100%')
        .padding(10)
        .backgroundColor($r('app.color.love_background'))
        .borderRadius(12)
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
        } else if (this.error.length > 0 && this.summary === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else {
          if (this.summary !== null) {
            this.summaryCard(this.summary)
          }
          if (this.entries.length === 0) {
            LoveEmptyState({ icon: 'wallet', title: '这个月还没有账目', message: '记下第一笔共同开支吧。' })
          } else {
            ForEach(this.entries, (entry: LedgerEntry) => {
              LoveSoftCard() {
                Row({ space: 8 }) {
                  Column({ space: 4 }) {
                    Row({ space: 6 }) {
                      Text(entry.title)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_text'))
                        .layoutWeight(1)
                      LovePill({ text: this.splitLabel(entry.split_type), tone: 'lavender' })
                      if (entry.category !== null && entry.category !== undefined) {
                        LovePill({ text: this.categoryLabel(entry.category), tone: 'peach' })
                      }
                    }
                    .width('100%')
                    Text(`${entry.payer_nickname} 支付 · ${entry.spent_on}`)
                      .fontSize(12)
                      .fontColor($r('app.color.love_secondary'))
                    if (entry.note !== null && entry.note !== undefined && entry.note.length > 0) {
                      Text(entry.note)
                        .fontSize(12)
                        .fontColor($r('app.color.love_secondary'))
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .onClick(() => {
                    this.openEditor(entry);
                  })
                  Column({ space: 6 }) {
                    Text(`¥${formatYuan(entry.amount_cents)}`)
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.love_text'))
                    Text('删除')
                      .fontSize(12)
                      .fontColor($r('app.color.love_rose'))
                      .onClick(() => {
                        this.remove(entry);
                      })
                  }
                  .alignItems(HorizontalAlign.End)
                }
                .width('100%')
              }
            }, (entry: LedgerEntry) => entry.leid)
            if (this.hasNext) {
              Text(this.loadingMore ? '加载中…' : '加载更多')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_primary'))
                .padding(10)
                .onClick(() => {
                  this.loadMore();
                })
            }
          }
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
        PageHeader({ title: '情侣账本' })
        Row({ space: 18 }) {
          Stack() {
            AppIcon({ name: 'chevron-left', iconSize: 20, color: $r('app.color.love_primary'), strokeWidth: 2.1 })
          }
          .width(36)
          .height(36)
          .borderRadius(18)
          .backgroundColor($r('app.color.love_surface'))
          .border({ width: 1, color: $r('app.color.love_outline') })
          .accessibilityText('上个月')
          .onClick(() => {
            this.shiftMonth(-1);
          })
          Text(this.monthKey)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
          Stack() {
            AppIcon({ name: 'chevron-right', iconSize: 20, color: $r('app.color.love_primary'), strokeWidth: 2.1 })
          }
          .width(36)
          .height(36)
          .borderRadius(18)
          .backgroundColor($r('app.color.love_surface'))
          .border({ width: 1, color: $r('app.color.love_outline') })
          .accessibilityText('下个月')
          .onClick(() => {
            this.shiftMonth(1);
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 2, bottom: 4 })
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
        title: '记一笔',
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
