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
  Plan,
  PlanChecklistItem,
  PlanList,
  PlanUpsert
} from '../core/Format';
import { optionalTrim, ymdToDate, dateToYmd } from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader,
  SegmentTabs
} from '../design/Components';
import { confirmDialog } from '../design/Components';

interface PlanStatusBody {
  status: string;
}

interface PlanChecklistBody {
  checklist: PlanChecklistItem[];
}

@Entry
@Component
struct PlansPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State plans: Plan[] = [];
  @State activeCount: number = 0;
  @State completedCount: number = 0;
  @State cancelledCount: number = 0;
  @State filterIndex: number = 0;
  @State pendingPlanIds: string[] = [];

  @State showEditor: boolean = false;
  @State editingId: string = '';
  @State titleDraft: string = '';
  @State descriptionDraft: string = '';
  @State locationDraft: string = '';
  @State dateEnabled: boolean = false;
  @State dateDraft: Date = new Date();
  @State priorityDraft: string = '100';
  @State checklist: PlanChecklistItem[] = [];
  @State newItemDraft: string = '';
  @State formError: string = '';
  @State saving: boolean = false;

  private refreshSeq: number = 0;
  private draftSession: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  private statusesForFilter(filter: number): string[] {
    if (filter === 1) {
      return ['planned', 'in_progress'];
    }
    if (filter === 2) {
      return ['done'];
    }
    if (filter === 3) {
      return ['cancelled'];
    }
    return [];
  }

  private async fetchPlans(statuses: string[]): Promise<PlanList> {
    const api = AppEnv.getInstance().api;
    const query: QueryParam[] = [new QueryParam('limit', '200')];
    if (statuses.length > 0) {
      query.push(new QueryParam('status', statuses.join(',')));
    }
    return api.get<PlanList>('/cottage/plans', query);
  }

  async refresh(): Promise<void> {
    const seq = ++this.refreshSeq;
    const filter = this.filterIndex;
    if (this.plans.length === 0) {
      this.loading = true;
    }
    try {
      const list = await this.fetchPlans(this.statusesForFilter(filter));
      if (seq !== this.refreshSeq || filter !== this.filterIndex) {
        return;
      }
      this.plans = list.items;
      this.activeCount = list.active;
      this.completedCount = list.completed;
      this.cancelledCount = list.cancelled;
      this.error = '';
    } catch (loadError) {
      if (seq !== this.refreshSeq || filter !== this.filterIndex) {
        return;
      }
      this.error = ApiError.describe(loadError as Object);
    } finally {
      if (seq === this.refreshSeq && filter === this.filterIndex) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private isPlanBusy(pid: string): boolean {
    return this.pendingPlanIds.includes(pid);
  }

  private setPlanBusy(pid: string, busy: boolean): void {
    const next: string[] = [];
    for (const known of this.pendingPlanIds) {
      if (known !== pid) {
        next.push(known);
      }
    }
    if (busy) {
      next.push(pid);
    }
    this.pendingPlanIds = next;
  }

  private statusLabel(status: string): string {
    if (status === 'done') return '已完成';
    if (status === 'cancelled') return '已取消';
    if (status === 'in_progress') return '进行中';
    return '计划中';
  }

  private statusTone(status: string): string {
    if (status === 'done') return 'mint';
    if (status === 'cancelled') return 'secondary';
    if (status === 'in_progress') return 'peach';
    return 'lavender';
  }

  private openEditor(plan: Plan | null): void {
    this.draftSession += 1;
    this.formError = '';
    this.saving = false;
    this.newItemDraft = '';
    if (plan === null) {
      this.editingId = '';
      this.titleDraft = '';
      this.descriptionDraft = '';
      this.locationDraft = '';
      this.dateEnabled = false;
      this.dateDraft = new Date();
      this.priorityDraft = '100';
      this.checklist = [];
    } else {
      this.editingId = plan.pid;
      this.titleDraft = plan.title;
      this.descriptionDraft = plan.description ?? '';
      this.locationDraft = plan.location ?? '';
      if (plan.plan_date !== null && plan.plan_date !== undefined && plan.plan_date.length > 0) {
        this.dateEnabled = true;
        this.dateDraft = ymdToDate(plan.plan_date);
      } else {
        this.dateEnabled = false;
        this.dateDraft = new Date();
      }
      this.priorityDraft = `${plan.priority}`;
      const list: PlanChecklistItem[] = [];
      for (const item of plan.checklist) {
        list.push({ key: item.key, text: item.text, done: item.done });
      }
      this.checklist = list;
    }
    this.showEditor = true;
  }

  private addChecklistItem(): void {
    const text = this.newItemDraft.trim();
    if (text.length === 0) {
      return;
    }
    if (this.checklist.length >= 30) {
      this.formError = '清单最多 30 项';
      return;
    }
    const next = this.checklist.slice();
    next.push({ key: null, text: text, done: false });
    this.checklist = next;
    this.newItemDraft = '';
    this.formError = '';
  }

  private toggleDraftItem(index: number): void {
    const next = this.checklist.slice();
    const current = next[index];
    next[index] = { key: current.key, text: current.text, done: !current.done };
    this.checklist = next;
  }

  private removeDraftItem(index: number): void {
    const next: PlanChecklistItem[] = [];
    for (let i = 0; i < this.checklist.length; i++) {
      if (i !== index) {
        next.push(this.checklist[i]);
      }
    }
    this.checklist = next;
  }

  private normalizedChecklist(): PlanChecklistItem[] {
    const out: PlanChecklistItem[] = [];
    for (const item of this.checklist) {
      const text = item.text.trim();
      if (text.length > 0) {
        out.push({ key: item.key, text: text, done: item.done });
      }
    }
    return out;
  }

  private async save(): Promise<void> {
    const title = this.titleDraft.trim();
    if (title.length === 0) {
      this.formError = '请输入计划标题';
      return;
    }
    const priority = Number(this.priorityDraft.trim());
    if (!Number.isInteger(priority) || priority < 0 || priority > 1000) {
      this.formError = '优先级需为 0-1000 的整数';
      return;
    }
    const body: PlanUpsert = {
      title: title,
      description: optionalTrim(this.descriptionDraft),
      location: optionalTrim(this.locationDraft),
      plan_date: this.dateEnabled ? dateToYmd(this.dateDraft) : null,
      priority: priority,
      checklist: this.normalizedChecklist()
    };
    const editingId = this.editingId;
    const session = this.draftSession;
    this.saving = true;
    this.formError = '';
    try {
      if (editingId.length > 0) {
        await AppEnv.getInstance().api.patch<Plan>(`/cottage/plans/${editingId}`, body);
      } else {
        await AppEnv.getInstance().api.post<Plan>('/cottage/plans', body);
      }
      if (session === this.draftSession) {
        this.message = editingId.length > 0 ? '计划已更新' : '计划已创建';
        this.showEditor = false;
      }
      await this.refresh();
      DataEvents.emit('plans');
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

  private replacePlan(updated: Plan): void {
    const next: Plan[] = [];
    for (const existing of this.plans) {
      next.push(existing.pid === updated.pid ? updated : existing);
    }
    this.plans = next;
  }

  private async togglePlanItem(plan: Plan, index: number): Promise<void> {
    if (this.isPlanBusy(plan.pid)) {
      return;
    }
    if (index < 0 || index >= plan.checklist.length) {
      return;
    }
    const updatedChecklist: PlanChecklistItem[] = [];
    for (let i = 0; i < plan.checklist.length; i++) {
      const item = plan.checklist[i];
      updatedChecklist.push({
        key: item.key,
        text: item.text,
        done: i === index ? !item.done : item.done
      });
    }
    const body: PlanChecklistBody = {
      checklist: updatedChecklist
    };
    this.setPlanBusy(plan.pid, true);
    try {
      const updated = await AppEnv.getInstance().api.patch<Plan>(`/cottage/plans/${plan.pid}`, body);
      this.replacePlan(updated);
      await this.refresh();
      DataEvents.emit('plans');
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    } finally {
      this.setPlanBusy(plan.pid, false);
    }
  }

  private async complete(plan: Plan): Promise<void> {
    try {
      const action = plan.status === 'done' ? 'reopen' : 'complete';
      await AppEnv.getInstance().api.post<Plan>(`/cottage/plans/${plan.pid}/${action}`);
      await this.refresh();
      DataEvents.emit('plans');
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    }
  }

  private async toggleCancel(plan: Plan): Promise<void> {
    const status = plan.status === 'cancelled' ? 'planned' : 'cancelled';
    const body: PlanStatusBody = { status: status };
    try {
      await AppEnv.getInstance().api.patch<Plan>(`/cottage/plans/${plan.pid}`, body);
      this.message = status === 'cancelled' ? '计划已取消' : '计划已恢复';
      await this.refresh();
      DataEvents.emit('plans');
    } catch (error) {
      this.message = ApiError.describe(error as Object);
    }
  }

  private remove(plan: Plan): void {
    confirmDialog('删除计划', `确定删除「${plan.title}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/plans/${plan.pid}`);
        this.message = '计划已删除';
        await this.refresh();
        DataEvents.emit('plans');
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private progressPercent(plan: Plan): number {
    if (plan.checklist.length === 0) {
      return plan.status === 'done' ? 100 : 0;
    }
    let done = 0;
    for (const item of plan.checklist) {
      if (item.done) done += 1;
    }
    return Math.round(done * 100 / plan.checklist.length);
  }

  private doneItems(plan: Plan): number {
    let done = 0;
    for (const item of plan.checklist) {
      if (item.done) done += 1;
    }
    return done;
  }

  @Builder
  private editorSheet() {
    ModalSheet({
      title: this.editingId.length > 0 ? '编辑计划' : '新建计划',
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
          label: '计划标题',
          value: this.titleDraft,
          placeholder: '例如：一起去看一次海',
          onChange: (value: string) => {
            this.titleDraft = value;
          }
        })
        LoveTextField({
          label: '描述（可选）',
          value: this.descriptionDraft,
          placeholder: '计划的内容…',
          multiline: true,
          minHeight: 72,
          onChange: (value: string) => {
            this.descriptionDraft = value;
          }
        })
        LoveTextField({
          label: '地点（可选）',
          value: this.locationDraft,
          placeholder: '去哪里做这件事',
          onChange: (value: string) => {
            this.locationDraft = value;
          }
        })
        Row() {
          Text('设置计划日期')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.dateEnabled })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.dateEnabled = isOn;
            })
        }
        .width('100%')
        if (this.dateEnabled) {
          DatePicker({
            start: new Date(2020, 0, 1),
            end: new Date(2100, 11, 31),
            selected: this.dateDraft
          })
            .onDateChange((value: Date) => {
            this.dateDraft = value;
          })
        }
        LoveTextField({
          label: '优先级（0-1000，默认 100）',
          value: this.priorityDraft,
          placeholder: '100',
          numeric: true,
          onChange: (value: string) => {
            this.priorityDraft = value;
          }
        })
        LoveSectionTitle({ text: `清单（${this.checklist.length}/30）` })
        if (this.checklist.length > 0) {
          Column({ space: 6 }) {
            ForEach(this.checklist, (item: PlanChecklistItem, index: number) => {
              Row({ space: 8 }) {
                Stack() {
                  AppIcon({
                    name: item.done ? 'check-circle' : 'circle',
                    iconSize: 18,
                    color: item.done ? $r('app.color.love_mint') : $r('app.color.love_secondary'),
                    strokeWidth: 1.9
                  })
                }
                .width(26)
                .height(26)
                .accessibilityText('切换清单项完成状态')
                .onClick(() => {
                  this.toggleDraftItem(index);
                })
                Text(item.text)
                  .fontSize(14)
                  .fontColor($r('app.color.love_text'))
                  .layoutWeight(1)
                Stack() {
                  AppIcon({ name: 'close', iconSize: 12, color: $r('app.color.love_rose'), strokeWidth: 2.1 })
                }
                .padding(4)
                .accessibilityText('移除清单项')
                .onClick(() => {
                  this.removeDraftItem(index);
                  })
              }
              .width('100%')
              .padding({ top: 4, bottom: 4 })
            }, (item: PlanChecklistItem, index: number) => `${index}-${item.key ?? ''}-${item.text}`)
          }
          .width('100%')
        }
        Row({ space: 8 }) {
          TextInput({ text: this.newItemDraft, placeholder: '添加清单项' })
            .fontSize(14)
            .fontColor($r('app.color.love_text'))
            .placeholderColor($r('app.color.love_secondary'))
            .backgroundColor($r('app.color.love_surface'))
            .borderRadius(12)
            .border({ width: 1, color: $r('app.color.love_outline') })
            .height(42)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.newItemDraft = value;
            })
          Button('添加', { type: ButtonType.Capsule })
            .fontSize(13)
            .fontColor($r('app.color.love_primary'))
            .backgroundColor('#1FB44A6F')
            .height(40)
            .enabled(this.newItemDraft.trim().length > 0 && this.checklist.length < 30)
            .onClick(() => {
              this.addChecklistItem();
            })
        }
        .width('100%')
        LoveErrorBanner({ message: this.formError })
        LovePrimaryButton({
          title: this.editingId.length > 0 ? '保存' : '创建计划',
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
  private planCard(plan: Plan) {
    LoveSoftCard() {
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text(plan.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
            .onClick(() => {
              this.openEditor(plan);
            })
          LovePill({ text: this.statusLabel(plan.status), tone: this.statusTone(plan.status) })
          Text('删除')
            .fontSize(12)
            .fontColor($r('app.color.love_rose'))
            .padding(4)
            .onClick(() => {
              this.remove(plan);
            })
        }
        .width('100%')
        if (plan.description !== null && plan.description !== undefined && plan.description.length > 0) {
          Text(plan.description)
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        }
        Row({ space: 8 }) {
          if (plan.location !== null && plan.location !== undefined && plan.location.length > 0) {
            Row({ space: 3 }) {
              AppIcon({ name: 'map-pin', iconSize: 11, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
              Text(plan.location)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
            .alignItems(VerticalAlign.Center)
          }
          if (plan.plan_date !== null && plan.plan_date !== undefined && plan.plan_date.length > 0) {
            Row({ space: 3 }) {
              AppIcon({ name: 'calendar', iconSize: 11, color: $r('app.color.love_secondary'), strokeWidth: 1.9 })
              Text(plan.plan_date)
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
            }
            .alignItems(VerticalAlign.Center)
          }
          Text(`优先级 ${plan.priority}`)
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        if (plan.checklist.length > 0) {
          Row() {
            Row()
              .width(`${this.progressPercent(plan)}%`)
              .height(6)
              .backgroundColor($r('app.color.love_primary'))
              .borderRadius(3)
          }
          .width('100%')
          .height(6)
          .backgroundColor($r('app.color.love_outline'))
          .borderRadius(3)
          Text(`清单进度 ${this.doneItems(plan)}/${plan.checklist.length}`)
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
          Column({ space: 4 }) {
            ForEach(plan.checklist, (item: PlanChecklistItem, index: number) => {
              Row({ space: 8 }) {
                Stack() {
                  AppIcon({
                    name: item.done ? 'check-circle' : 'circle',
                    iconSize: 16,
                    color: item.done ? $r('app.color.love_mint') : $r('app.color.love_secondary'),
                    strokeWidth: 1.9
                  })
                }
                .width(24)
                .height(24)
                .opacity(this.isPlanBusy(plan.pid) ? 0.4 : 1)
                .accessibilityText('切换清单项完成状态')
                .onClick(() => {
                  if (!this.isPlanBusy(plan.pid)) {
                    this.togglePlanItem(plan, index);
                  }
                  })
                Text(item.text)
                  .fontSize(13)
                  .fontColor($r('app.color.love_text'))
                  .decoration({
                    type: item.done ? TextDecorationType.LineThrough : TextDecorationType.None
                  })
                  .layoutWeight(1)
              }
              .width('100%')
            }, (item: PlanChecklistItem, index: number) => `${index}-${item.key ?? ''}-${item.text}`)
          }
          .width('100%')
        }
        Row({ space: 10 }) {
          if (plan.status === 'cancelled') {
            Text('恢复计划')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_primary'))
              .onClick(() => {
                this.toggleCancel(plan);
              })
          } else if (plan.status === 'done') {
            Text('重新打开')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_primary'))
              .onClick(() => {
                this.complete(plan);
              })
          } else {
            Text('标记完成')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_mint'))
              .onClick(() => {
                this.complete(plan);
              })
            Text('取消计划')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
              .onClick(() => {
                this.toggleCancel(plan);
              })
          }
          Blank()
          if (plan.completed_by_nickname !== null && plan.completed_by_nickname !== undefined && plan.status === 'done') {
            Text(`${plan.completed_by_nickname} 完成`)
              .fontSize(11)
              .fontColor($r('app.color.love_secondary'))
          }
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
          LovePill({ text: `进行中 ${this.activeCount}`, tone: 'primary' })
          LovePill({ text: `完成 ${this.completedCount}`, tone: 'mint' })
          LovePill({ text: `取消 ${this.cancelledCount}`, tone: 'secondary' })
        }
        .width('100%')
        if (this.error.length > 0 && this.plans.length > 0) {
          LoveErrorBanner({ message: this.error })
        }
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.plans.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.plans.length === 0) {
          LoveEmptyState({ icon: 'calendar', title: '还没有计划', message: '把想一起完成的事列成清单吧。' })
        } else {
          ForEach(this.plans, (plan: Plan) => {
            this.planCard(plan)
          }, (plan: Plan) => plan.pid)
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
        PageHeader({ title: '共同计划' })
        SegmentTabs({
          labels: ['全部', '进行中', '已完成', '已取消'],
          selected: this.filterIndex,
          onSelect: (index: number) => {
            if (index === this.filterIndex) {
              return;
            }
            this.filterIndex = index;
            this.plans = [];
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
        title: '新建计划',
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
