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

import { image } from '@kit.ImageKit';
import { promptAction } from '@kit.ArkUI';
import { MediaService } from '../net/MediaService';
import { AppNav } from '../app/SessionStore';
import { AppEnv } from '../app/AppEnv';
import { ServerSettings } from '../app/ServerSettings';

export const RADIUS_CARD: number = 20;
export const RADIUS_FIELD: number = 14;
export const RADIUS_SMALL: number = 12;
export const PAGE_PADDING: number = 16;
export const CARD_SHADOW_COLOR: string = '#14000000';
export const GRADIENT_START_ANGLE: number = 135;
export const BODY_FONT_SIZE: number = 15;
export const CAPTION_FONT_SIZE: number = 12;
export const TITLE_FONT_SIZE: number = 20;

export const TINT_PRIMARY: string = '#1FB44A6F';
export const TINT_ROSE: string = '#1FFF5C8A';
export const TINT_MINT: string = '#2456C8A5';
export const TINT_LAVENDER: string = '#249B87F5';
export const TINT_PEACH: string = '#24FF9A76';
export const TINT_SECONDARY: string = '#1A8A6E78';

export function toast(message: string): void {
  promptAction.showToast({ message: message, duration: 2000 });
}

export function confirmDialog(title: string, message: string, onConfirm: () => void): void {
  AlertDialog.show({
    title: title,
    message: message,
    primaryButton: {
      value: '取消',
      action: () => {
      }
    },
    secondaryButton: {
      value: '确定',
      action: () => {
        onConfirm();
      }
    }
  });
}

@Component
export struct LoveSoftCard {
  @Builder emptyContent() {
  }

  @BuilderParam content: () => void = this.emptyContent;

  build() {
    Column() {
      this.content()
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(RADIUS_CARD)
    .shadow({ radius: 10, color: CARD_SHADOW_COLOR, offsetX: 0, offsetY: 3 })
  }
}

@Component
export struct LoveSectionTitle {
  @Prop text: string = '';

  build() {
    Text(this.text)
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.love_secondary'))
      .width('100%')
  }
}

@Component
export struct LovePrimaryButton {
  @Prop title: string = '';
  @Prop loading: boolean = false;
  @Prop usable: boolean = true;
  onTap: () => void = () => {
  };

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 8 }) {
        if (this.loading) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(Color.White)
        }
        Text(this.title)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')
      .height(50)
      .borderRadius(25)
      .linearGradient({
        angle: GRADIENT_START_ANGLE,
        colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
      })
    }
    .padding(0)
    .width('100%')
    .height(50)
    .backgroundColor(Color.Transparent)
    .enabled(!(this.loading || !this.usable))
    .opacity(this.loading || !this.usable ? 0.6 : 1)
    .onClick(() => {
      if (!this.loading && this.usable) {
        this.onTap();
      }
    })
  }
}

@Component
export struct LoveSecondaryButton {
  @Prop title: string = '';
  @Prop loading: boolean = false;
  @Prop usable: boolean = true;
  onTap: () => void = () => {
  };

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 8 }) {
        if (this.loading) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.love_primary'))
        }
        Text(this.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_primary'))
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')
    }
    .width('100%')
    .height(42)
    .backgroundColor(Color.Transparent)
    .border({ width: 1, color: $r('app.color.love_outline') })
    .enabled(!(this.loading || !this.usable))
    .opacity(this.loading || !this.usable ? 0.6 : 1)
    .onClick(() => {
      if (!this.loading && this.usable) {
        this.onTap();
      }
    })
  }
}

@Component
export struct LoveTextField {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop placeholder: string = '';
  @Prop password: boolean = false;
  @Prop multiline: boolean = false;
  @Prop minHeight: number = 46;
  @Prop numeric: boolean = false;
  @Prop usable: boolean = true;
  onChange: (value: string) => void = () => {
  };

  private inputType(): InputType {
    if (this.password) {
      return InputType.Password;
    }
    if (this.numeric) {
      return InputType.Number;
    }
    return InputType.Normal;
  }

  build() {
    Column({ space: 6 }) {
      if (this.label.length > 0) {
        Text(this.label)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
      }
      if (this.multiline) {
        TextArea({ text: this.value, placeholder: this.placeholder })
          .enabled(this.usable)
          .opacity(this.usable ? 1 : 0.6)
          .fontSize(15)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_background'))
          .borderRadius(RADIUS_FIELD)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .padding(12)
          .constraintSize({ minHeight: this.minHeight })
          .onChange((value: string) => {
            this.onChange(value);
          })
      } else {
        TextInput({ text: this.value, placeholder: this.placeholder })
          .enabled(this.usable)
          .opacity(this.usable ? 1 : 0.6)
          .type(this.inputType())
          .fontSize(15)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_background'))
          .borderRadius(RADIUS_FIELD)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .height(46)
          .padding({ left: 12, right: 12 })
          .onChange((value: string) => {
            this.onChange(value);
          })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}

@Component
export struct LoveErrorBanner {
  @Prop message: string = '';

  build() {
    if (this.message.length > 0) {
      Text(this.message)
        .fontSize(13)
        .fontColor($r('app.color.love_rose'))
        .width('100%')
        .padding(10)
        .backgroundColor(TINT_ROSE)
        .borderRadius(12)
    }
  }
}

@Component
export struct LoveSuccessBanner {
  @Prop message: string = '';

  build() {
    if (this.message.length > 0) {
      Text(this.message)
        .fontSize(13)
        .fontColor($r('app.color.love_mint'))
        .width('100%')
        .padding(10)
        .backgroundColor(TINT_MINT)
        .borderRadius(12)
    }
  }
}

@Component
export struct LovePill {
  @Prop text: string = '';
  @Prop tone: string = 'primary';

  private toneColor(): ResourceColor {
    if (this.tone === 'mint') return $r('app.color.love_mint');
    if (this.tone === 'lavender') return $r('app.color.love_lavender');
    if (this.tone === 'rose') return $r('app.color.love_rose');
    if (this.tone === 'peach') return $r('app.color.love_peach');
    if (this.tone === 'secondary') return $r('app.color.love_secondary');
    if (this.tone === 'gold') return $r('app.color.love_gold');
    if (this.tone === 'silver') return $r('app.color.love_silver');
    if (this.tone === 'bronze') return $r('app.color.love_bronze');
    return $r('app.color.love_primary');
  }

  private toneBackground(): string {
    if (this.tone === 'mint') return TINT_MINT;
    if (this.tone === 'lavender') return TINT_LAVENDER;
    if (this.tone === 'rose') return TINT_ROSE;
    if (this.tone === 'peach') return TINT_PEACH;
    if (this.tone === 'secondary') return TINT_SECONDARY;
    return TINT_PRIMARY;
  }

  build() {
    Text(this.text)
      .fontSize(11)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.toneColor())
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .backgroundColor(this.toneBackground())
      .borderRadius(12)
  }
}

@Component
export struct LoveEmptyState {
  @Prop icon: string = '✨';
  @Prop title: string = '';
  @Prop message: string = '';

  build() {
    Column({ space: 10 }) {
      Text(this.icon)
        .fontSize(38)
        .opacity(0.6)
      Text(this.title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .textAlign(TextAlign.Center)
      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ top: 32, bottom: 32, left: 16, right: 16 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct LoveLoadingView {
  @Prop text: string = '加载中…';

  build() {
    Column({ space: 10 }) {
      LoadingProgress()
        .width(32)
        .height(32)
        .color($r('app.color.love_primary'))
      Text(this.text)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
    }
    .width('100%')
    .padding({ top: 40, bottom: 40 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct LoveErrorView {
  @Prop message: string = '';
  @Prop showRetry: boolean = true;
  onRetry: () => void = () => {
  };

  build() {
    Column({ space: 12 }) {
      Text('📡')
        .fontSize(32)
      Text(this.message)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
        .textAlign(TextAlign.Center)
      if (this.showRetry) {
        Button('重试', { type: ButtonType.Capsule })
          .fontSize(14)
          .fontColor($r('app.color.love_primary'))
          .backgroundColor(Color.Transparent)
          .border({ width: 1, color: $r('app.color.love_outline') })
          .height(36)
          .padding({ left: 22, right: 22 })
          .onClick(() => {
            this.onRetry();
          })
      }
    }
    .width('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct LoveImage {
  @Prop @Watch('onPathChanged') path: string = '';
  @Prop preferThumb: boolean = false;
  @Prop imageRadius: number = 12;
  @State pixel: image.PixelMap | null = null;
  @State failed: boolean = false;
  private loadToken: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  onPathChanged(): void {
    this.load();
  }

  private async load(): Promise<void> {
    this.loadToken += 1;
    const token = this.loadToken;
    if (this.path.length === 0) {
      this.pixel = null;
      this.failed = true;
      return;
    }
    const result = await MediaService.loadPixelMap(this.path, this.preferThumb);
    if (token !== this.loadToken) {
      return;
    }
    if (result === null) {
      this.pixel = null;
      this.failed = true;
    } else {
      this.pixel = result;
      this.failed = false;
    }
  }

  build() {
    if (this.pixel !== null) {
      Image(this.pixel)
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .borderRadius(this.imageRadius)
    } else {
      Column() {
        if (this.failed) {
          Text('🖼')
            .fontSize(22)
            .fontColor($r('app.color.love_secondary'))
        } else {
          LoadingProgress()
            .width(20)
            .height(20)
            .color($r('app.color.love_primary'))
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.love_outline'))
      .borderRadius(this.imageRadius)
    }
  }
}

@Component
export struct PageHeader {
  @Prop title: string = '';
  @Prop showBack: boolean = true;
  @Prop subtitle: string = '';
  @Builder noTrailing() {
  }

  @BuilderParam trailing: () => void = this.noTrailing;

  build() {
    Row({ space: 8 }) {
      if (this.showBack) {
        Text('‹')
          .fontSize(34)
          .fontWeight(FontWeight.Regular)
          .fontColor($r('app.color.love_text'))
          .width(36)
          .height(44)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            AppNav.back();
          })
      }
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.love_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(11)
            .fontColor($r('app.color.love_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      this.trailing()
    }
    .width('100%')
    .height(52)
    .padding({ left: this.showBack ? 4 : 16, right: 12 })
    .backgroundColor($r('app.color.love_background'))
  }
}

@Component
export struct TopBar {
  @Prop title: string = '';

  private menuItems(): MenuElement[] {
    return [
      {
        value: '时间线',
        action: () => {
          AppNav.push('pages/TimelinePage');
        }
      },
      {
        value: '时间胶囊',
        action: () => {
          AppNav.push('pages/CapsulesPage');
        }
      },
      {
        value: '设置',
        action: () => {
          AppNav.push('pages/SettingsPage');
        }
      },
      {
        value: ServerSettings.isConfigured ? `服务器：${ServerSettings.displayAddress}` : '服务器：未配置',
        enabled: false,
        action: () => {
        }
      },
      {
        value: '退出登录',
        action: () => {
          AppEnv.getInstance().session.logout().catch(() => {
            toast('本地会话清理失败，请重启应用后重试');
          });
        }
      }
    ];
  }

  build() {
    Row({ space: 2 }) {
      Text(this.title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.love_text'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('🔍')
        .fontSize(19)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          AppNav.push('pages/SearchPage');
        })
      Text('🔔')
        .fontSize(18)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          AppNav.push('pages/NotificationsPage');
        })
      Text('⋯')
        .fontSize(24)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .bindMenu(this.menuItems())
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 6 })
    .backgroundColor($r('app.color.love_background'))
  }
}

@Component
export struct StatusChip {
  @Prop label: string = '';
  @Prop active: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Text(this.label)
      .fontSize(13)
      .fontWeight(this.active ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.active ? Color.White : $r('app.color.love_secondary'))
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(this.active ? $r('app.color.love_primary') : $r('app.color.love_surface'))
      .border({ width: 1, color: this.active ? $r('app.color.love_primary') : $r('app.color.love_outline') })
      .borderRadius(18)
      .onClick(() => {
        this.onTap();
      })
  }
}

@Component
export struct SegmentTabs {
  @Prop labels: string[] = [];
  @Prop selected: number = 0;
  onSelect: (index: number) => void = () => {
  };

  build() {
    Row({ space: 4 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Text(label)
          .fontSize(13)
          .fontWeight(index === this.selected ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(index === this.selected ? Color.White : $r('app.color.love_secondary'))
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .padding({ top: 7, bottom: 7 })
          .backgroundColor(index === this.selected ? $r('app.color.love_primary') : Color.Transparent)
          .borderRadius(10)
          .onClick(() => {
            this.onSelect(index);
          })
      }, (label: string, index: number) => `${index}-${label}`)
    }
    .width('100%')
    .padding(3)
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(12)
    .border({ width: 1, color: $r('app.color.love_outline') })
  }
}

@Component
export struct LoadingRow {
  @Prop text: string = '加载中…';

  build() {
    Row({ space: 8 }) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color($r('app.color.love_primary'))
      Text(this.text)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .padding(12)
  }
}

@Component
export struct ModalSheet {
  @Prop title: string = '';
  @Prop sheetHeight: string = '85%';
  onClose: () => void = () => {
  };

  @Builder emptyContent() {
  }

  @BuilderParam content: () => void = this.emptyContent;

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.onClose();
        })
      Column() {
        Row() {
          Text(this.title)
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
          Text('取消')
            .fontSize(15)
            .fontColor($r('app.color.love_primary'))
            .padding(8)
            .onClick(() => {
              this.onClose();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 8, top: 8, bottom: 8 })

        Scroll() {
          Column() {
            this.content()
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 28 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height(this.sheetHeight)
      .backgroundColor($r('app.color.love_background'))
      .borderRadius({ topLeft: 20, topRight: 20 })
    }
    .width('100%')
    .height('100%')
  }
}

@Component
export struct CopyRow {
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Column({ space: 4 }) {
      Text(this.label)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_secondary'))
      Text(this.value)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor($r('app.color.love_background'))
        .borderRadius(12)
        .border({ width: 1, color: $r('app.color.love_outline') })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
