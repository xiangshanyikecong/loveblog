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
import {
  PrivacyAccount,
  PrivacyCounts,
  PrivacyEncryption,
  PrivacyModule,
  PrivacySummary
} from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePill,
  LoveSectionTitle,
  LoveSoftCard,
  PageHeader
} from '../design/Components';

@Entry
@Component
struct PrivacyCenterPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State summary: PrivacySummary | null = null;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.summary === null) {
      this.loading = true;
    }
    try {
      this.summary = await AppEnv.getInstance().api.get<PrivacySummary>('/privacy/summary');
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private statCell(label: string, value: number | null | undefined) {
    return `${label} ${value ?? 0}`;
  }

  private moduleProtectionTone(protection: PrivacyCounts | null | undefined): string {
    if (protection === null || protection === undefined) {
      return 'secondary';
    }
    if ((protection.end_to_end_encrypted ?? 0) > 0) return 'mint';
    if ((protection.server_masked ?? 0) > 0) return 'lavender';
    return 'secondary';
  }

  private moduleProtectionLabel(protection: PrivacyCounts | null | undefined): string {
    if (protection === null || protection === undefined) {
      return '';
    }
    if ((protection.end_to_end_encrypted ?? 0) > 0) return '端到端加密';
    if ((protection.server_masked ?? 0) > 0) return '服务端脱敏';
    if ((protection.server_readable ?? 0) > 0) return '服务端可读';
    return '';
  }

  private accessSummary(access: PrivacyCounts | null | undefined): string {
    if (access === null || access === undefined) {
      return '';
    }
    const parts: string[] = [];
    const pub = access['public'] ?? 0;
    if (pub > 0) parts.push(`公开 ${pub}`);
    if ((access.signed_in ?? 0) > 0) parts.push(`登录可见 ${access.signed_in ?? 0}`);
    if ((access.partners ?? 0) > 0) parts.push(`仅彼此 ${access.partners ?? 0}`);
    if ((access.author_only ?? 0) > 0) parts.push(`仅作者 ${access.author_only ?? 0}`);
    if ((access.password ?? 0) > 0) parts.push(`密码保护 ${access.password ?? 0}`);
    return parts.join(' · ');
  }

  private encryptionDetail(scope: PrivacyEncryption): string {
    const parts: string[] = [];
    if (scope.algorithm !== null && scope.algorithm !== undefined) parts.push(scope.algorithm);
    if (scope.kdf !== null && scope.kdf !== undefined) {
      parts.push(`${scope.kdf}${scope.iterations !== null && scope.iterations !== undefined ? ' ' + scope.iterations : ''}`);
    }
    parts.push(`已加密 ${scope.encrypted_count}/${scope.item_count} 项`);
    return parts.join(' · ');
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.summary === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.summary !== null) {
          LoveErrorBanner({ message: this.error })
          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '可见范围统计' })
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(`${this.summary.totals?.public ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_primary'))
                  Text('公开')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.totals?.signed_in ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_primary'))
                  Text('登录可见')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.totals?.partners ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_primary'))
                  Text('仅彼此')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.totals?.author_only ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_primary'))
                  Text('仅作者')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.totals?.password ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_primary'))
                  Text('密码保护')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
              }
              .width('100%')
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '数据保护方式' })
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(`${this.summary.protection?.end_to_end_encrypted ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_mint'))
                  Text('端到端加密')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.protection?.server_readable ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_secondary'))
                  Text('服务端可读')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
                Column({ space: 2 }) {
                  Text(`${this.summary.protection?.server_masked ?? 0}`)
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.love_lavender'))
                  Text('服务端脱敏')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
              }
              .width('100%')
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '各模块隐私' })
              ForEach(this.summary.modules, (module: PrivacyModule) => {
                Column({ space: 4 }) {
                  Row({ space: 8 }) {
                    Text(module.label)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .layoutWeight(1)
                    Text(`${module.total}`)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                    if (this.moduleProtectionLabel(module.protection).length > 0) {
                      LovePill({
                        text: this.moduleProtectionLabel(module.protection),
                        tone: this.moduleProtectionTone(module.protection)
                      })
                    }
                  }
                  .width('100%')
                  if (this.accessSummary(module.access).length > 0) {
                    Text(this.accessSummary(module.access))
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                      .width('100%')
                  }
                  if (module.note !== null && module.note !== undefined && module.note.length > 0) {
                    Text(module.note)
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                      .width('100%')
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ top: 4, bottom: 4 })
              }, (module: PrivacyModule) => module.key)
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '端到端加密状态' })
              ForEach(this.summary.encryption, (scope: PrivacyEncryption) => {
                Column({ space: 4 }) {
                  Row({ space: 8 }) {
                    Text(scope.label)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .layoutWeight(1)
                    LovePill({
                      text: scope.initialized ? '已启用' : '未启用',
                      tone: scope.initialized ? 'mint' : 'secondary'
                    })
                  }
                  .width('100%')
                  Text(this.encryptionDetail(scope))
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding({ top: 4, bottom: 4 })
              }, (scope: PrivacyEncryption) => scope.scope)
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 6 }) {
              LoveSectionTitle({ text: '账号安全快照' })
              this.infoRow('昵称', this.summary.account.nickname)
              this.infoRow(
                '最近登录',
                this.summary.account.last_login_at !== null && this.summary.account.last_login_at !== undefined
                  ? `${this.summary.account.last_login_ip ?? '—'} · ${Format.formatDateTime(Format.parseServerDate(this.summary.account.last_login_at) ?? Date.now())}`
                  : '—'
              )
              this.infoRow(
                '最近改密',
                this.summary.account.password_changed_at !== null && this.summary.account.password_changed_at !== undefined
                  ? Format.formatDateTime(Format.parseServerDate(this.summary.account.password_changed_at) ?? Date.now())
                  : '—'
              )
              this.infoRow('会话版本', `${this.summary.account.session_version}`)
            }
            .width('100%')
          }

          Text(`报告生成于 ${Format.formatDateTime(Format.parseServerDate(this.summary.generated_at) ?? Date.now())}`)
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
        }
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  @Builder
  private infoRow(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
      Blank()
      Text(value)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  build() {
    Column() {
      PageHeader({ title: '隐私中心' })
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
