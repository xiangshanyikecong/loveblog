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
  ChangePasswordBody,
  ConfirmBody,
  LoginDevice,
  SecurityProfile,
  SecurityUserList,
  TotpCodeBody,
  TotpDisableBody,
  TotpEnabled,
  TotpSetup,
  TotpStatus
} from '../core/Format';
import { validPassword } from '../core/Format';
import { Format } from '../core/Format';
import {
  AppIcon,
  CopyRow,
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
  PageHeader
} from '../design/Components';
import { confirmDialog, toast } from '../design/Components';

@Entry
@Component
struct SecurityCenterPage {
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State working: boolean = false;
  @State error: string = '';
  @State message: string = '';
  @State profiles: SecurityProfile[] = [];
  @State devices: LoginDevice[] = [];
  @State totp: TotpStatus | null = null;

  @State showChangePwd: boolean = false;
  @State oldPwd: string = '';
  @State newPwd: string = '';
  @State changeError: string = '';

  @State showTotpSetup: boolean = false;
  @State totpStage: number = 0;
  @State totpSetup: TotpSetup | null = null;
  @State totpCode: string = '';
  @State totpError: string = '';
  @State recoveryCodes: string[] = [];
  @State totpConfirming: boolean = false;

  @State showTotpDisable: boolean = false;
  @State disableCode: string = '';
  @State disablePassword: string = '';
  @State disableError: string = '';

  private selfUid: string = '';
  private totpSetupPending: boolean = false;

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.profiles.length === 0) {
      this.loading = true;
    }
    try {
      const users = await AppEnv.getInstance().api.get<SecurityUserList>('/security/users');
      const totp = await AppEnv.getInstance().api.get<TotpStatus>('/auth/totp/status');
      const devices = await AppEnv.getInstance().api.get<LoginDevice[]>('/auth/devices');
      this.profiles = users.items;
      this.totp = totp;
      this.devices = devices;
      this.error = '';
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private roleLabel(role: string): string {
    if (role === 'PartnerA') return '伴侣 A';
    if (role === 'PartnerB') return '伴侣 B';
    return '访客';
  }

  private isFrozen(profile: SecurityProfile): boolean {
    if (profile.login_freeze_until === null || profile.login_freeze_until === undefined) {
      return false;
    }
    const until = Format.parseServerDate(profile.login_freeze_until);
    return until !== null && until > Date.now();
  }

  private openChangePwd(): void {
    this.oldPwd = '';
    this.newPwd = '';
    this.changeError = '';
    this.showChangePwd = true;
  }

  private async submitChangePwd(): Promise<void> {
    if (this.oldPwd.length === 0) {
      this.changeError = '请输入当前密码';
      return;
    }
    if (!validPassword(this.newPwd)) {
      this.changeError = '新密码至少 8 位，且需同时包含字母和数字';
      return;
    }
    this.working = true;
    this.changeError = '';
    try {
      const body: ChangePasswordBody = { old_password: this.oldPwd, new_password: this.newPwd };
      await AppEnv.getInstance().api.post<SecurityProfile>(`/security/users/${this.selfUid}/change-password`, body);
      this.showChangePwd = false;
      toast('密码已修改，请重新登录');
      AppEnv.getInstance().session.markSessionExpired();
    } catch (error) {
      this.changeError = ApiError.describe(error as Object);
    } finally {
      this.working = false;
    }
  }

  private revokeOtherSessions(): void {
    confirmDialog('撤销其他会话', '将撤销除当前设备外的所有登录会话。下一次请求需要重新登录，确定继续吗？', async () => {
      this.working = true;
      try {
        const body: ConfirmBody = { confirm: true };
        await AppEnv.getInstance().api.postVoid(`/security/users/${this.selfUid}/revoke-own-sessions`, body);
        toast('会话已撤销，请重新登录');
        AppEnv.getInstance().session.markSessionExpired();
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      } finally {
        this.working = false;
      }
    });
  }

  private unlock(profile: SecurityProfile): void {
    const body: ConfirmBody = { confirm: true };
    AppEnv.getInstance().api.postVoid(`/security/users/${profile.uid}/unlock`, body).then(async () => {
      this.message = '账号已解冻';
      await this.refresh();
    }).catch((error: Object) => {
      this.message = ApiError.describe(error);
    });
  }

  private openTotpSetup(): void {
    if (this.totpSetupPending) {
      return;
    }
    this.showTotpSetup = true;
    this.totpStage = 0;
    this.totpSetup = null;
    this.totpCode = '';
    this.totpError = '';
    this.recoveryCodes = [];
    this.beginTotpSetup();
  }

  private async beginTotpSetup(): Promise<void> {
    if (this.totpSetupPending) {
      return;
    }
    this.totpSetupPending = true;
    this.totpStage = 0;
    this.totpError = '';
    try {
      const setup = await AppEnv.getInstance().api.post<TotpSetup>('/auth/totp/setup');
      this.totpSetup = setup;
      this.totpStage = 1;
    } catch (error) {
      this.totpSetup = null;
      this.totpStage = 1;
      this.totpError = ApiError.describe(error as Object);
    } finally {
      this.totpSetupPending = false;
    }
  }

  private async confirmTotp(): Promise<void> {
    const code = this.totpCode.trim();
    if (code.length < 6) {
      this.totpError = '请输入 6 位验证码';
      return;
    }
    if (this.totpConfirming) {
      return;
    }
    this.working = true;
    this.totpConfirming = true;
    this.totpError = '';
    try {
      const body: TotpCodeBody = { code: code };
      const enabled = await AppEnv.getInstance().api.post<TotpEnabled>('/auth/totp/enable', body);
      this.recoveryCodes = enabled.recovery_codes;
      this.totpStage = 2;
      this.showTotpSetup = true;
      await this.refresh();
    } catch (error) {
      this.totpError = ApiError.describe(error as Object);
    } finally {
      this.working = false;
      this.totpConfirming = false;
    }
  }

  private openTotpDisable(): void {
    this.disableCode = '';
    this.disablePassword = '';
    this.disableError = '';
    this.showTotpDisable = true;
  }

  private async submitTotpDisable(): Promise<void> {
    const code = this.disableCode.trim();
    if (code.length < 6) {
      this.disableError = '请输入验证码或恢复码';
      return;
    }
    if (this.disablePassword.length === 0) {
      this.disableError = '请输入当前密码';
      return;
    }
    this.working = true;
    this.disableError = '';
    try {
      const body: TotpDisableBody = { code: code, password: this.disablePassword };
      await AppEnv.getInstance().api.post<TotpStatus>('/auth/totp/disable', body);
      this.showTotpDisable = false;
      this.message = '两步验证已关闭';
      await this.refresh();
    } catch (error) {
      this.disableError = ApiError.describe(error as Object);
    } finally {
      this.working = false;
    }
  }

  private removeDevice(device: LoginDevice): void {
    confirmDialog('移除设备', `确定移除「${device.device_name}」吗？`, async () => {
      try {
        await AppEnv.getInstance().api.delVoid(`/auth/devices/${device.did}`);
        this.message = '设备已移除';
        await this.refresh();
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  private removeAllDevices(): void {
    confirmDialog('移除全部设备', '将移除所有已记录设备并需要重新登录，确定继续吗？', async () => {
      try {
        await AppEnv.getInstance().api.delVoid('/auth/devices');
        this.message = '已移除全部设备，请重新登录';
        await this.refresh();
      } catch (error) {
        this.message = ApiError.describe(error as Object);
      }
    });
  }

  @Builder
  private changePwdSheet() {
    ModalSheet({
      title: '修改密码',
      sheetHeight: '62%',
      onClose: () => {
        this.showChangePwd = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('修改密码后所有会话都会失效，需要使用新密码重新登录。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '当前密码',
          value: this.oldPwd,
          placeholder: '当前密码',
          password: true,
          onChange: (value: string) => {
            this.oldPwd = value;
          }
        })
        LoveTextField({
          label: '新密码',
          value: this.newPwd,
          placeholder: '至少 8 位，包含字母与数字',
          password: true,
          onChange: (value: string) => {
            this.newPwd = value;
          }
        })
        LoveErrorBanner({ message: this.changeError })
        LovePrimaryButton({
          title: '修改密码',
          loading: this.working,
          onTap: () => {
            this.submitChangePwd();
          }
        })
      }
      .width('100%')
    }
  }

  private totpSecret(): string {
    return this.totpSetup !== null ? this.totpSetup.secret : '';
  }

  private totpUri(): string {
    return this.totpSetup !== null ? this.totpSetup.uri : '';
  }

  @Builder
  private totpSetupSheet() {
    ModalSheet({
      title: '启用两步验证',
      sheetHeight: '86%',
      onClose: () => {
        if (this.totpConfirming || this.totpSetupPending) {
          return;
        }
        this.showTotpSetup = false;
      }
    }) {
      Column({ space: 12 }) {
        if (this.totpStage === 0) {
          LoveLoadingView({ text: '生成密钥…' })
        } else if (this.totpStage === 1) {
          if (this.totpSetup !== null) {
            Text('在身份验证器中添加以下密钥，或直接使用 otpauth 链接，然后输入 6 位验证码完成启用。')
              .fontSize(13)
              .fontColor($r('app.color.love_secondary'))
              .width('100%')
            CopyRow({ label: '密钥', value: this.totpSecret() })
            CopyRow({ label: 'otpauth URI', value: this.totpUri() })
            LoveTextField({
              label: '验证码',
              value: this.totpCode,
              placeholder: '6 位验证码',
              numeric: true,
              onChange: (value: string) => {
                this.totpCode = value;
              }
            })
            LoveErrorBanner({ message: this.totpError })
            LovePrimaryButton({
              title: '确认启用',
              loading: this.working,
              usable: this.totpCode.trim().length >= 6,
              onTap: () => {
                this.confirmTotp();
              }
            })
          } else {
            LoveErrorBanner({ message: this.totpError })
            LovePrimaryButton({
              title: '重试',
              onTap: () => {
                this.beginTotpSetup();
              }
            })
          }
        } else {
          Row({ space: 6 }) {
            AppIcon({ name: 'alert-triangle', iconSize: 16, color: $r('app.color.love_rose'), strokeWidth: 1.9 })
            Text('恢复码只显示这一次，请立即妥善保存。每个恢复码只能使用一次。')
              .fontSize(13)
              .fontColor($r('app.color.love_rose'))
              .layoutWeight(1)
          }
          .width('100%')
          Column({ space: 4 }) {
            ForEach(this.recoveryCodes, (code: string) => {
              Text(code)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.love_text'))
                .width('100%')
            }, (code: string) => code)
          }
          .width('100%')
          .padding(12)
          .backgroundColor($r('app.color.love_surface'))
          .borderRadius(12)
          LovePrimaryButton({
            title: '我已完成保存',
            usable: !this.totpConfirming,
            onTap: () => {
              if (this.totpConfirming) {
                return;
              }
              this.showTotpSetup = false;
            }
          })
        }
      }
      .width('100%')
    }
  }

  @Builder
  private totpDisableSheet() {
    ModalSheet({
      title: '关闭两步验证',
      sheetHeight: '62%',
      onClose: () => {
        this.showTotpDisable = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('请输入当前验证码（或恢复码）以及账号密码以关闭两步验证。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '验证码或恢复码',
          value: this.disableCode,
          placeholder: '6 位验证码或 xxxx-xxxx',
          onChange: (value: string) => {
            this.disableCode = value;
          }
        })
        LoveTextField({
          label: '当前密码',
          value: this.disablePassword,
          placeholder: '当前密码',
          password: true,
          onChange: (value: string) => {
            this.disablePassword = value;
          }
        })
        LoveErrorBanner({ message: this.disableError })
        LovePrimaryButton({
          title: '关闭两步验证',
          loading: this.working,
          usable: this.disableCode.trim().length >= 6 && this.disablePassword.length > 0,
          onTap: () => {
            this.submitTotpDisable();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private infoRow(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(12)
        .fontColor($r('app.color.love_secondary'))
      Blank()
      Text(value)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.profiles.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else {
          LoveErrorBanner({ message: this.error })
          ForEach(this.profiles, (profile: SecurityProfile) => {
            LoveSoftCard() {
              Column({ space: 6 }) {
                Row({ space: 6 }) {
                  Text(profile.nickname)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.love_text'))
                  LovePill({ text: this.roleLabel(profile.role), tone: 'lavender' })
                  if (profile.uid === this.selfUid) {
                    LovePill({ text: '我', tone: 'primary' })
                  }
                  Blank()
                  if (this.isFrozen(profile)) {
                    LovePill({ text: '登录冻结中', tone: 'rose' })
                  } else {
                    LovePill({ text: '正常', tone: 'mint' })
                  }
                }
                .width('100%')
                this.infoRow('连续失败次数', `${profile.login_failed_count}`)
                this.infoRow(
                  '最近登录',
                  profile.last_login_at !== null && profile.last_login_at !== undefined
                    ? `${profile.last_login_ip ?? '—'} · ${Format.formatDateTime(Format.parseServerDate(profile.last_login_at) ?? Date.now())}`
                    : '—'
                )
                if (profile.password_changed_at !== null && profile.password_changed_at !== undefined) {
                  this.infoRow('最近改密', Format.formatDateTime(Format.parseServerDate(profile.password_changed_at) ?? Date.now()))
                }
                this.infoRow('会话版本', `${profile.session_version}`)
                if (this.isFrozen(profile)) {
                  LoveSecondaryButton({
                    title: '解冻该账号',
                    loading: this.working,
                    onTap: () => {
                      this.unlock(profile);
                    }
                  })
                }
              }
              .width('100%')
            }
          }, (profile: SecurityProfile) => profile.uid)

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '我的账号操作' })
              LoveSecondaryButton({
                title: '修改密码',
                onTap: () => {
                  this.openChangePwd();
                }
              })
              LoveSecondaryButton({
                title: '撤销其他会话',
                loading: this.working,
                onTap: () => {
                  this.revokeOtherSessions();
                }
              })
              Text('修改密码或撤销会话后，当前令牌也会失效，需要重新登录。')
                .fontSize(11)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '两步验证（TOTP）' })
              if (this.totp !== null) {
                Row({ space: 6 }) {
                  AppIcon({
                    name: 'shield-check',
                    iconSize: 16,
                    color: this.totp.enabled ? $r('app.color.love_mint') : $r('app.color.love_secondary'),
                    strokeWidth: 1.9
                  })
                  Text(this.totp.enabled
                    ? `已启用 · 剩余恢复码 ${this.totp.recovery_codes_remaining} 个`
                    : '未启用两步验证')
                    .fontSize(13)
                    .fontColor($r('app.color.love_text'))
                    .layoutWeight(1)
                }
                .width('100%')
                if (this.totp.enabled) {
                  LoveSecondaryButton({
                    title: '关闭两步验证',
                    onTap: () => {
                      this.openTotpDisable();
                    }
                  })
                } else {
                  LovePrimaryButton({
                    title: '启用两步验证',
                    onTap: () => {
                      this.openTotpSetup();
                    }
                  })
                }
              }
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '登录设备' })
              if (this.devices.length === 0) {
                Text('暂无设备记录。')
                  .fontSize(13)
                  .fontColor($r('app.color.love_secondary'))
                  .width('100%')
              } else {
                ForEach(this.devices, (device: LoginDevice) => {
                  Row({ space: 8 }) {
                    Column({ space: 2 }) {
                      Text(device.device_name)
                        .fontSize(13)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.love_text'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(`${device.ip ?? '—'} · ${device.last_login_at !== null && device.last_login_at !== undefined ? Format.formatDateTime(Format.parseServerDate(device.last_login_at) ?? Date.now()) : '—'}`)
                        .fontSize(11)
                        .fontColor($r('app.color.love_secondary'))
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text('移除')
                      .fontSize(12)
                      .fontColor($r('app.color.love_rose'))
                      .padding(4)
                      .onClick(() => {
                        this.removeDevice(device);
                      })
                  }
                  .width('100%')
                }, (device: LoginDevice) => device.did)
                LoveSecondaryButton({
                  title: '移除全部设备',
                  loading: this.working,
                  onTap: () => {
                    this.removeAllDevices();
                  }
                })
                Text('移除设备后需要重新登录。')
                  .fontSize(11)
                  .fontColor($r('app.color.love_secondary'))
                  .width('100%')
              }
            }
            .width('100%')
          }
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
    Stack() {
      Column() {
        PageHeader({ title: '安全中心' })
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

      if (this.showChangePwd) {
        this.changePwdSheet()
      }
      if (this.showTotpSetup) {
        this.totpSetupSheet()
      }
      if (this.showTotpDisable) {
        this.totpDisableSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
