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
import { MediaService, PickedImage } from '../net/MediaService';
import {
  PartnerUpdateRequest,
  RegisterRequest,
  SettingsPutBody,
  SiteSettings,
  UploadResult,
  UserProfile
} from '../core/Format';
import { dateToYmd, validPassword, ymdToDate } from '../core/Format';
import {
  AppIcon,
  IconBadge,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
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
struct SettingsPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State message: string = '';
  @State busy: boolean = false;
  @State settings: SiteSettings | null = null;
  @State siteNameDraft: string = '';
  @State loveDateEnabled: boolean = false;
  @State loveDate: Date = new Date();
  @State nicknameDraft: string = '';
  @State nicknameError: string = '';

  @State showInvite: boolean = false;
  @State inviteUsername: string = '';
  @State invitePassword: string = '';
  @State inviteNickname: string = '';
  @State inviteError: string = '';
  @State inviteSubmitting: boolean = false;

  private draftsLoaded: boolean = false;

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    try {
      const settings = await AppEnv.getInstance().api.get<SiteSettings>('/settings');
      this.settings = settings;
      this.error = '';
      if (!this.draftsLoaded) {
        this.draftsLoaded = true;
        this.siteNameDraft = settings.site_name;
        const profile = AppEnv.getInstance().session.profile;
        this.nicknameDraft = profile !== null ? profile.nickname : '';
        if (settings.love_start_date !== null && settings.love_start_date !== undefined && settings.love_start_date.length > 0) {
          this.loveDateEnabled = true;
          this.loveDate = ymdToDate(settings.love_start_date);
        } else {
          this.loveDateEnabled = false;
        }
      }
    } catch (loadError) {
      this.error = ApiError.describe(loadError as Object);
    } finally {
      this.loading = false;
    }
  }

  private myAvatarPath(): string {
    const profile = AppEnv.getInstance().session.profile;
    if (profile === null) {
      return '';
    }
    if (this.settings !== null) {
      if (profile.role === 'PartnerA' && this.settings.partner_a_avatar !== null && this.settings.partner_a_avatar !== undefined) {
        return this.settings.partner_a_avatar;
      }
      if (profile.role !== 'PartnerA' && this.settings.partner_b_avatar !== null && this.settings.partner_b_avatar !== undefined) {
        return this.settings.partner_b_avatar;
      }
    }
    return profile.avatar ?? '';
  }

  private async putSettings(body: SettingsPutBody, okMessage: string): Promise<void> {
    this.busy = true;
    this.error = '';
    try {
      this.settings = await AppEnv.getInstance().api.put<SiteSettings>('/settings', body);
      this.message = okMessage;
    } catch (saveError) {
      this.error = ApiError.describe(saveError as Object);
    } finally {
      this.busy = false;
    }
  }

  private async saveSiteName(): Promise<void> {
    const name = this.siteNameDraft.trim();
    if (name.length === 0) {
      this.error = '站点名称不能为空';
      return;
    }
    const body: SettingsPutBody = { site_name: name };
    await this.putSettings(body, '设置已保存');
  }

  private async saveLoveDate(): Promise<void> {
    const body: SettingsPutBody = { love_start_date: `${dateToYmd(this.loveDate)}T00:00:00Z` };
    await this.putSettings(body, '恋爱开始日已保存');
  }

  private async onLoveDateToggle(enabled: boolean): Promise<void> {
    this.loveDateEnabled = enabled;
    if (!enabled) {
      const body: SettingsPutBody = { love_start_date: '' };
      await this.putSettings(body, '恋爱开始日已清除');
    }
  }

  private async setAllowRegistration(allowed: boolean): Promise<void> {
    const body: SettingsPutBody = { allow_registration: allowed };
    await this.putSettings(body, '注册设置已更新');
  }

  private async uploadAvatar(): Promise<void> {
    const picked: PickedImage[] = await MediaService.pickImages(1);
    if (picked.length === 0) {
      return;
    }
    const profile = AppEnv.getInstance().session.profile;
    if (profile === null) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const uploaded = await MediaService.uploadImage(picked[0].bytes, '/uploads/avatars');
      const body: SettingsPutBody = {};
      if (profile.role === 'PartnerA') {
        body.partner_a_avatar = uploaded.url;
      } else {
        body.partner_b_avatar = uploaded.url;
      }
      this.settings = await AppEnv.getInstance().api.put<SiteSettings>('/settings', body);
      const updatedProfile: UserProfile = {
        uid: profile.uid,
        username: profile.username,
        nickname: profile.nickname,
        avatar: uploaded.url,
        role: profile.role
      };
      AppEnv.getInstance().session.updateProfile(updatedProfile);
      this.message = '头像已更新';
    } catch (uploadError) {
      this.error = ApiError.describe(uploadError as Object);
    } finally {
      this.busy = false;
    }
  }

  private async saveNickname(): Promise<void> {
    const nickname = this.nicknameDraft.trim();
    if (nickname.length === 0) {
      this.nicknameError = '昵称不能为空';
      return;
    }
    const profile = AppEnv.getInstance().session.profile;
    if (profile === null) {
      this.nicknameError = '登录状态已失效';
      return;
    }
    this.busy = true;
    this.nicknameError = '';
    try {
      const body: PartnerUpdateRequest = { nickname: nickname };
      const updated = await AppEnv.getInstance().api.put<UserProfile>(`/auth/partners/${profile.uid}`, body);
      AppEnv.getInstance().session.updateProfile(updated);
      this.message = '昵称已保存';
    } catch (saveError) {
      this.nicknameError = ApiError.describe(saveError as Object);
    } finally {
      this.busy = false;
    }
  }

  private openInvite(): void {
    this.inviteUsername = '';
    this.invitePassword = '';
    this.inviteNickname = '';
    this.inviteError = '';
    this.showInvite = true;
  }

  private async submitInvite(): Promise<void> {
    const username = this.inviteUsername.trim();
    const nickname = this.inviteNickname.trim();
    if (!/^[a-z0-9_]{3,32}$/.test(username)) {
      this.inviteError = '用户名需为 3-32 位小写字母、数字或下划线';
      return;
    }
    if (!validPassword(this.invitePassword)) {
      this.inviteError = '密码至少 8 位，且需同时包含字母和数字';
      return;
    }
    if (nickname.length === 0) {
      this.inviteError = '请输入昵称';
      return;
    }
    this.inviteSubmitting = true;
    this.inviteError = '';
    try {
      const body: RegisterRequest = {
        username: username,
        password: this.invitePassword,
        nickname: nickname,
        role: 'PartnerB'
      };
      await AppEnv.getInstance().api.post<UserProfile>('/auth/register', body);
      this.showInvite = false;
      this.message = '已邀请另一半加入';
    } catch (inviteFailure) {
      this.inviteError = ApiError.describe(inviteFailure as Object);
    } finally {
      this.inviteSubmitting = false;
    }
  }

  private logout(): void {
    confirmDialog('退出登录', '确定退出当前账号吗？', () => {
      AppEnv.getInstance().session.logout().catch(() => {
        toast('本地会话清理失败，请重启应用后重试');
      });
    });
  }

  @Builder
  private inviteSheet() {
    ModalSheet({
      title: '邀请另一半',
      sheetHeight: '68%',
      onClose: () => {
        this.showInvite = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('为另一半创建 PartnerB 账号。创建后请把用户名与初始密码告诉对方，并提醒对方登录后修改密码。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '用户名',
          value: this.inviteUsername,
          placeholder: '3-32 位小写字母、数字或下划线',
          onChange: (value: string) => {
            this.inviteUsername = value;
          }
        })
        LoveTextField({
          label: '初始密码',
          value: this.invitePassword,
          placeholder: '至少 8 位，包含字母与数字',
          password: true,
          onChange: (value: string) => {
            this.invitePassword = value;
          }
        })
        LoveTextField({
          label: '对方昵称',
          value: this.inviteNickname,
          placeholder: '对方在恋爱记中的昵称',
          onChange: (value: string) => {
            this.inviteNickname = value;
          }
        })
        LoveErrorBanner({ message: this.inviteError })
        LovePrimaryButton({
          title: '邀请加入',
          loading: this.inviteSubmitting,
          onTap: () => {
            this.submitInvite();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private entryRow(icon: string, title: string, route: string) {
    Row({ space: 10 }) {
      IconBadge({ name: icon, tone: 'primary', boxSize: 34, iconSize: 17 })
      Text(title)
        .fontSize(15)
        .fontColor($r('app.color.love_text'))
        .layoutWeight(1)
      AppIcon({ name: 'chevron-right', iconSize: 16, color: $r('app.color.love_secondary'), strokeWidth: 2 })
    }
    .width('100%')
    .padding({ top: 8, bottom: 8 })
    .onClick(() => {
      AppNav.push(route);
    })
  }

  @Builder
  private pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        LoveErrorBanner({ message: this.error })
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.settings === null) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.refresh();
            }
          })
        } else if (this.settings !== null) {
          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '站点设置' })
              LoveTextField({
                label: '站点名称',
                value: this.siteNameDraft,
                placeholder: '站点名称',
                onChange: (value: string) => {
                  this.siteNameDraft = value;
                }
              })
              LoveSecondaryButton({
                title: '保存站点名称',
                loading: this.busy,
                onTap: () => {
                  this.saveSiteName();
                }
              })
              Row() {
                Text('设置恋爱开始日')
                  .fontSize(15)
                  .fontColor($r('app.color.love_text'))
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.loveDateEnabled })
                  .selectedColor($r('app.color.love_primary'))
                  .onChange((isOn: boolean) => {
                    this.onLoveDateToggle(isOn);
                  })
              }
              .width('100%')
              if (this.loveDateEnabled) {
                DatePicker({
                  start: new Date(2000, 0, 1),
                  end: new Date(2100, 11, 31),
                  selected: this.loveDate
                })
                  .onDateChange((value: Date) => {
            this.loveDate = value;
          })
                LoveSecondaryButton({
                  title: '保存恋爱开始日',
                  loading: this.busy,
                  onTap: () => {
                    this.saveLoveDate();
                  }
                })
              }
              Row() {
                Column({ space: 2 }) {
                  Text('允许新用户注册')
                    .fontSize(15)
                    .fontColor($r('app.color.love_text'))
                  Text('关闭后访客将无法自行注册账号')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.settings.allow_registration })
                  .selectedColor($r('app.color.love_primary'))
                  .onChange((isOn: boolean) => {
                    this.setAllowRegistration(isOn);
                  })
              }
              .width('100%')
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 10 }) {
              LoveSectionTitle({ text: '个人资料' })
              Row({ space: 12 }) {
                LoveImage({ path: this.myAvatarPath(), imageRadius: 34 })
                  .width(68)
                  .height(68)
                Column({ space: 6 }) {
                  LoveSecondaryButton({
                    title: this.busy ? '上传中…' : '更换头像',
                    loading: this.busy,
                    onTap: () => {
                      this.uploadAvatar();
                    }
                  })
                  Text('头像会自动压缩后上传')
                    .fontSize(11)
                    .fontColor($r('app.color.love_secondary'))
                }
                .layoutWeight(1)
              }
              .width('100%')
              LoveTextField({
                label: '昵称',
                value: this.nicknameDraft,
                placeholder: '你的昵称',
                onChange: (value: string) => {
                  this.nicknameDraft = value;
                }
              })
              LoveErrorBanner({ message: this.nicknameError })
              LoveSecondaryButton({
                title: '保存昵称',
                loading: this.busy,
                onTap: () => {
                  this.saveNickname();
                }
              })
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column({ space: 8 }) {
              LoveSectionTitle({ text: '邀请另一半' })
              Text('为另一半创建 PartnerB 账号，让两个人共享同一个私有实例。')
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .width('100%')
              LoveSecondaryButton({
                title: '邀请另一半',
                onTap: () => {
                  this.openInvite();
                }
              })
            }
            .width('100%')
          }

          LoveSoftCard() {
            Column() {
              LoveSectionTitle({ text: '账户与隐私' })
              this.entryRow('shield', '安全中心', 'pages/SecurityCenterPage')
              this.entryRow('eye-off', '隐私中心', 'pages/PrivacyCenterPage')
              this.entryRow('trash', '回收站', 'pages/RecycleBinPage')
            }
            .width('100%')
          }

          Button('退出登录', { type: ButtonType.Capsule })
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_rose'))
            .height(46)
            .width('100%')
            .backgroundColor(Color.Transparent)
            .border({ width: 1, color: $r('app.color.love_rose') })
            .onClick(() => {
              this.logout();
            })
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
        PageHeader({ title: '设置' })
        this.pageBody()
      }
      .width('100%')
      .height('100%')

      if (this.showInvite) {
        this.inviteSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
