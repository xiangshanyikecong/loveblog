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
import { ServerSettings } from '../app/ServerSettings';
import { CookieJar } from '../app/CookieJar';
import { ApiError } from '../core/Format';
import { Format } from '../core/Format';
import {
  BootstrapRegisterRequest,
  BootstrapStatus,
  LoginRequest,
  PasswordRecoveryRequest,
  TokenResponse,
  UserProfile
} from '../core/Format';
import {
  AppIcon,
  LoveErrorBanner,
  LovePrimaryButton,
  LoveSecondaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet
} from '../design/Components';

@Component
export struct LoginView {
  @State serverAddress: string = '';
  @State username: string = '';
  @State password: string = '';
  @State totpCode: string = '';
  @State showTotpField: boolean = false;
  @State loading: boolean = false;
  @State testingConnection: boolean = false;
  @State addressLocked: boolean = false;
  @State connectionOk: string = '';
  @State error: string = '';
  @State showBootstrapEntry: boolean = false;
  @State showBootstrapSheet: boolean = false;
  @State showRecoverySheet: boolean = false;

  @State bootstrapToken: string = '';
  @State bootstrapUsername: string = '';
  @State bootstrapPassword: string = '';
  @State bootstrapNickname: string = '';
  @State bootstrapSiteName: string = '';
  @State bootstrapDateEnabled: boolean = false;
  @State bootstrapDate: Date = new Date();
  @State bootstrapSubmitting: boolean = false;
  @State bootstrapError: string = '';

  @State recoveryUsername: string = '';
  @State recoveryPassword: string = '';
  @State recoveryToken: string = '';
  @State recoverySubmitting: boolean = false;
  @State recoveryError: string = '';

  private bootstrapCheckedFor: string = '';

  aboutToAppear(): void {
    this.serverAddress = ServerSettings.displayAddress;
    this.checkBootstrapStatus(this.serverAddress);
  }

  private validateAddress(raw: string): string | null {
    return ServerSettings.validateInput(raw);
  }

  private operationBusy(): boolean {
    return this.loading || this.testingConnection || this.bootstrapSubmitting || this.recoverySubmitting;
  }

  private static isInvalidVerificationCode(detail: string): boolean {
    const trimmed = detail.trim();
    if (trimmed.length === 0) {
      return false;
    }
    const lower = trimmed.toLowerCase();
    if (lower === 'invalid verification code' || lower === 'invalid_verification_code' ||
      lower === 'invalid totp code' || lower === 'invalid_totp_code' ||
      lower === 'invalid totp' || lower === 'invalid_totp') {
      return true;
    }
    if (lower.includes('verification code') && lower.includes('invalid')) {
      return true;
    }
    if (lower.includes('totp') && lower.includes('invalid')) {
      return true;
    }
    return trimmed.includes('验证码') &&
      (trimmed.includes('错误') || trimmed.includes('不正确') || trimmed.includes('无效'));
  }

  private presentableLoginError(error: Object): string {
    if (error instanceof ApiError) {
      if (error.kind === 'http' && error.status === 401) {
        if (error.detail === 'totp_required') {
          return '该账号已启用两步验证，请输入 6 位验证码或恢复码';
        }
        if (LoginView.isInvalidVerificationCode(error.detail)) {
          return '验证码不正确，请重新输入';
        }
        return '用户名或密码错误';
      }
      if (error.kind === 'http' && error.status === 403) {
        return error.detail.length > 0 ? error.detail : '账号被冻结或封禁，请稍后再试';
      }
      if (error.kind === 'http' && error.status === 429) {
        return '尝试过于频繁，请稍后再试';
      }
      return error.message;
    }
    return ApiError.describe(error);
  }

  private async checkBootstrapStatus(explicitAddress?: string): Promise<void> {
    const address = (explicitAddress !== undefined ? explicitAddress : this.serverAddress).trim();
    const invalid = address.length === 0 ||
      this.validateAddress(address) !== null ||
      address !== ServerSettings.displayAddress;
    if (invalid) {
      this.bootstrapCheckedFor = address;
      this.showBootstrapEntry = false;
      return;
    }
    if (this.bootstrapCheckedFor === address) {
      return;
    }
    this.bootstrapCheckedFor = address;
    try {
      const status = await AppEnv.getInstance().api.get<BootstrapStatus>('/auth/bootstrap-status');
      this.showBootstrapEntry = !status.bootstrapped;
    } catch (requestError) {
      this.showBootstrapEntry = false;
    }
  }

  private async testConnection(): Promise<void> {
    if (this.operationBusy()) {
      return;
    }
    const candidate = this.serverAddress;
    const validation = this.validateAddress(candidate);
    if (validation !== null) {
      this.error = validation;
      this.connectionOk = '';
      return;
    }
    this.testingConnection = true;
    this.addressLocked = true;
    this.error = '';
    this.connectionOk = '';
    try {
      const message = await AppEnv.getInstance().api.checkHealth(candidate);
      ServerSettings.setAddress(candidate);
      this.connectionOk = message;
      this.bootstrapCheckedFor = '';
      await this.checkBootstrapStatus(ServerSettings.displayAddress);
    } catch (requestError) {
      this.error = ApiError.describe(requestError as Object);
    } finally {
      this.testingConnection = false;
      this.addressLocked = false;
    }
  }

  private async login(): Promise<void> {
    if (this.operationBusy()) {
      return;
    }
    const candidate = this.serverAddress;
    const validation = this.validateAddress(candidate);
    if (validation !== null) {
      this.error = validation;
      return;
    }
    if (this.username.trim().length === 0 || this.password.length === 0) {
      this.error = '请输入用户名和密码';
      return;
    }
    this.loading = true;
    this.addressLocked = true;
    this.error = '';
    const operationBase = ServerSettings.setAddress(candidate);
    const request: LoginRequest = {
      username: this.username.trim(),
      password: this.password
    };
    const code = this.totpCode.trim();
    if (code.length > 0) {
      request.totp_code = code;
    }
    let stage: string = 'login';
    try {
      await AppEnv.getInstance().api.post<TokenResponse>('/auth/login', request);
      stage = 'profile';
      if (ServerSettings.apiBase !== operationBase) {
        throw new Error('服务器地址已变化，请重新登录');
      }
      const profile = await AppEnv.getInstance().api.get<UserProfile>('/auth/me');
      if (ServerSettings.apiBase !== operationBase) {
        throw new Error('服务器地址已变化，请重新登录');
      }
      await AppEnv.getInstance().session.handleLoginSuccess(profile);
    } catch (loginError) {
      if (stage === 'login') {
        if (loginError instanceof ApiError && loginError.kind === 'http' && loginError.status === 401 &&
          loginError.detail === 'totp_required') {
          this.showTotpField = true;
          this.error = '该账号已启用两步验证，请输入 6 位验证码或恢复码';
        } else if (loginError instanceof ApiError && loginError.kind === 'http' && loginError.status === 401 &&
          LoginView.isInvalidVerificationCode(loginError.detail)) {
          this.showTotpField = true;
          this.error = '验证码不正确，请重新输入';
        } else {
          this.error = this.presentableLoginError(loginError as Object);
        }
      } else {
        try {
          await CookieJar.clear();
        } catch (clearError) {
          // Report the original login failure.
        }
        if (loginError instanceof ApiError && loginError.kind === 'http' && loginError.status === 401) {
          this.error = '登录成功但会话未保持。若使用 http 自部署，请确认服务端 COOKIE_SECURE 未强制开启，且反代未误传 X-Forwarded-Proto: https';
        } else {
          this.error = ApiError.describe(loginError as Object);
        }
      }
    } finally {
      this.loading = false;
      this.addressLocked = false;
    }
  }

  private openBootstrap(): void {
    if (this.operationBusy()) {
      return;
    }
    this.bootstrapToken = '';
    this.bootstrapUsername = '';
    this.bootstrapPassword = '';
    this.bootstrapNickname = '';
    this.bootstrapSiteName = '';
    this.bootstrapDateEnabled = false;
    this.bootstrapDate = new Date();
    this.bootstrapError = '';
    this.showBootstrapSheet = true;
  }

  private openRecovery(): void {
    if (this.operationBusy()) {
      return;
    }
    this.recoveryUsername = '';
    this.recoveryPassword = '';
    this.recoveryToken = '';
    this.recoveryError = '';
    this.showRecoverySheet = true;
  }

  private async submitBootstrap(): Promise<void> {
    if (this.operationBusy()) {
      return;
    }
    const validation = this.validateAddress(this.serverAddress);
    if (validation !== null) {
      this.bootstrapError = validation;
      return;
    }
    if (this.bootstrapToken.trim().length === 0) {
      this.bootstrapError = '请输入初始化令牌';
      return;
    }
    if (!/^[a-z0-9_]{3,32}$/.test(this.bootstrapUsername.trim())) {
      this.bootstrapError = '用户名需为 3-32 位小写字母、数字或下划线';
      return;
    }
    if (!LoginView.validPassword(this.bootstrapPassword)) {
      this.bootstrapError = '密码至少 8 位，且需同时包含字母和数字';
      return;
    }
    if (this.bootstrapNickname.trim().length === 0) {
      this.bootstrapError = '请输入昵称';
      return;
    }
    let isoStart: string | undefined = undefined;
    if (this.bootstrapDateEnabled) {
      const p = Format.parts(this.bootstrapDate.getTime());
      const utc = new Date(Date.UTC(p.year, p.month - 1, p.day, 0, 0, 0));
      isoStart = utc.toISOString();
    }
    const payload: BootstrapRegisterRequest = {
      username: this.bootstrapUsername.trim(),
      password: this.bootstrapPassword,
      nickname: this.bootstrapNickname.trim(),
      role: 'PartnerA'
    };
    if (this.bootstrapSiteName.trim().length > 0) {
      payload.site_name = this.bootstrapSiteName.trim();
    }
    if (isoStart !== undefined) {
      payload.love_start_date = isoStart;
    }
    this.bootstrapSubmitting = true;
    this.addressLocked = true;
    this.bootstrapError = '';
    ServerSettings.setAddress(this.serverAddress);
    try {
      await AppEnv.getInstance().api.post<UserProfile>(
        '/auth/bootstrap', payload, '', this.bootstrapToken.trim()
      );
      this.bootstrapCheckedFor = '';
      this.showBootstrapEntry = false;
      this.showBootstrapSheet = false;
      this.connectionOk = '初始化成功，请使用新账号登录';
      this.error = '';
      this.username = this.bootstrapUsername.trim();
    } catch (submitError) {
      this.bootstrapError = ApiError.describe(submitError as Object);
    } finally {
      this.bootstrapSubmitting = false;
      this.addressLocked = false;
    }
  }

  private async submitRecovery(): Promise<void> {
    if (this.operationBusy()) {
      return;
    }
    const validation = this.validateAddress(this.serverAddress);
    if (validation !== null) {
      this.recoveryError = validation;
      return;
    }
    if (this.recoveryUsername.trim().length === 0 || this.recoveryToken.trim().length === 0) {
      this.recoveryError = '请填写用户名与恢复令牌';
      return;
    }
    if (!LoginView.validPassword(this.recoveryPassword)) {
      this.recoveryError = '新密码至少 8 位，且需同时包含字母和数字';
      return;
    }
    const payload: PasswordRecoveryRequest = {
      username: this.recoveryUsername.trim(),
      new_password: this.recoveryPassword
    };
    this.recoverySubmitting = true;
    this.addressLocked = true;
    this.recoveryError = '';
    ServerSettings.setAddress(this.serverAddress);
    try {
      await AppEnv.getInstance().api.postVoid(
        '/auth/password-recovery', payload, '', this.recoveryToken.trim()
      );
      this.showRecoverySheet = false;
      this.connectionOk = '密码已重置，请使用新密码登录';
    } catch (submitError) {
      this.recoveryError = ApiError.describe(submitError as Object);
    } finally {
      this.recoverySubmitting = false;
      this.addressLocked = false;
    }
  }

  private static validPassword(password: string): boolean {
    if (password.length < 8) {
      return false;
    }
    let hasLetter = false;
    let hasDigit = false;
    for (let i = 0; i < password.length; i++) {
      const ch = password.charAt(i);
      if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
        hasLetter = true;
      } else if (ch >= '0' && ch <= '9') {
        hasDigit = true;
      }
    }
    return hasLetter && hasDigit;
  }

  @Builder
  private loginBody() {
    Scroll() {
      Column({ space: 18 }) {
        Column({ space: 10 }) {
          Stack() {
            AppIcon({ name: 'heart', iconSize: 38, color: Color.White, strokeWidth: 1.6, filled: true })
          }
          .width(82)
          .height(82)
          .borderRadius(26)
          .linearGradient({
            angle: 135,
            colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
          })
          .shadow({ radius: 18, color: '#38F25C85', offsetX: 0, offsetY: 8 })
          Text('恋爱记')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
            .margin({ top: 4 })
          Text('属于你们两个人的私密记录空间')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
        }
        .width('100%')
        .padding({ top: 26, bottom: 6 })
        .alignItems(HorizontalAlign.Center)

        LoveSoftCard() {
          LoveSectionTitle({ text: '服务器' })
          LoveTextField({
            label: '服务器地址',
            value: this.serverAddress,
            placeholder: 'https://你的域名 或 http://192.168.1.5:8000',
            usable: !this.addressLocked,
            onChange: (value: string) => {
              this.serverAddress = value;
              this.checkBootstrapStatus();
            }
          })
          Text('直连后端请填写 :8000 端口；反向代理域名可省略路径，应用会自动补全 /api/v1。正式环境请使用 HTTPS。')
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
          LoveSecondaryButton({
            title: '测试连接',
            icon: 'server',
            loading: this.testingConnection,
            onTap: () => {
              this.testConnection();
            }
          })
          LoveSuccessBanner({ message: this.connectionOk })
        }

        LoveSoftCard() {
          LoveSectionTitle({ text: '账号' })
          LoveTextField({
            label: '用户名',
            value: this.username,
            placeholder: '用户名',
            onChange: (value: string) => {
              this.username = value;
            }
          })
          LoveTextField({
            label: '密码',
            value: this.password,
            placeholder: '密码',
            password: true,
            onChange: (value: string) => {
              this.password = value;
            }
          })
          if (this.showTotpField) {
            LoveTextField({
              label: '两步验证码',
              value: this.totpCode,
              placeholder: '6 位验证码或 xxxx-xxxx 恢复码',
              onChange: (value: string) => {
                this.totpCode = value;
              }
            })
          }
          LoveErrorBanner({ message: this.error })
          LovePrimaryButton({
            title: '登录',
            icon: 'heart',
            loading: this.loading,
            onTap: () => {
              this.login();
            }
          })
        }

        if (this.showBootstrapEntry) {
          Row({ space: 6 }) {
            AppIcon({ name: 'sparkles', iconSize: 16, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
            Text('首次部署？初始化站点')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.love_primary'))
          }
          .alignItems(VerticalAlign.Center)
          .justifyContent(FlexAlign.Center)
          .width('100%')
          .onClick(() => {
            this.openBootstrap();
          })
        }
        Text('忘记密码？使用恢复令牌重置')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.openRecovery();
          })
        Text('版本 0.1.0')
          .fontSize(11)
          .fontColor($r('app.color.love_secondary'))
          .opacity(0.7)
          .padding({ top: 8 })
      }
      .width('100%')
      .padding(20)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
  }

  @Builder
  private bootstrapSheet() {
    ModalSheet({
      title: '初始化站点',
      onClose: () => {
        if (this.bootstrapSubmitting) {
          return;
        }
        this.showBootstrapSheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('初始化会创建第一位伴侣（Partner A）与站点设置，之后可在设置中邀请另一半。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
        LoveTextField({
          label: '初始化令牌',
          value: this.bootstrapToken,
          placeholder: '服务端 BOOTSTRAP_SETUP_TOKEN',
          password: true,
          onChange: (value: string) => {
            this.bootstrapToken = value;
          }
        })
        LoveTextField({
          label: '用户名',
          value: this.bootstrapUsername,
          placeholder: '3-32 位小写字母、数字或下划线',
          onChange: (value: string) => {
            this.bootstrapUsername = value;
          }
        })
        LoveTextField({
          label: '密码',
          value: this.bootstrapPassword,
          placeholder: '至少 8 位，包含字母与数字',
          password: true,
          onChange: (value: string) => {
            this.bootstrapPassword = value;
          }
        })
        LoveTextField({
          label: '昵称',
          value: this.bootstrapNickname,
          placeholder: '昵称',
          onChange: (value: string) => {
            this.bootstrapNickname = value;
          }
        })
        LoveTextField({
          label: '站点名称',
          value: this.bootstrapSiteName,
          placeholder: '可选，例如：我们的小屋',
          onChange: (value: string) => {
            this.bootstrapSiteName = value;
          }
        })
        Row() {
          Text('设置恋爱开始日')
            .fontSize(15)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.bootstrapDateEnabled })
            .selectedColor($r('app.color.love_primary'))
            .onChange((isOn: boolean) => {
              this.bootstrapDateEnabled = isOn;
            })
        }
        .width('100%')
        if (this.bootstrapDateEnabled) {
          Text(`已选择：${Format.formatDate(this.bootstrapDate.getTime())}`)
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
          DatePicker({
            start: new Date(2000, 0, 1),
            end: new Date(2100, 11, 31),
            selected: this.bootstrapDate
          })
            .onDateChange((value: Date) => {
            this.bootstrapDate = value;
          })
        }
        LoveErrorBanner({ message: this.bootstrapError })
        LovePrimaryButton({
          title: '完成初始化',
          loading: this.bootstrapSubmitting,
          onTap: () => {
            this.submitBootstrap();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private recoverySheet() {
    ModalSheet({
      title: '重置密码',
      onClose: () => {
        if (this.recoverySubmitting) {
          return;
        }
        this.showRecoverySheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('使用服务器初始化令牌重置密码，重置后请使用新密码登录。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
        LoveTextField({
          label: '用户名',
          value: this.recoveryUsername,
          placeholder: '用户名',
          onChange: (value: string) => {
            this.recoveryUsername = value;
          }
        })
        LoveTextField({
          label: '新密码',
          value: this.recoveryPassword,
          placeholder: '至少 8 位，包含字母与数字',
          password: true,
          onChange: (value: string) => {
            this.recoveryPassword = value;
          }
        })
        LoveTextField({
          label: '恢复令牌',
          value: this.recoveryToken,
          placeholder: 'BOOTSTRAP_SETUP_TOKEN',
          password: true,
          onChange: (value: string) => {
            this.recoveryToken = value;
          }
        })
        LoveErrorBanner({ message: this.recoveryError })
        LovePrimaryButton({
          title: '重置密码',
          loading: this.recoverySubmitting,
          onTap: () => {
            this.submitRecovery();
          }
        })
      }
      .width('100%')
    }
  }

  build() {
    Stack() {
      this.loginBody()
      if (this.showBootstrapSheet) {
        this.bootstrapSheet()
      }
      if (this.showRecoverySheet) {
        this.recoverySheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
