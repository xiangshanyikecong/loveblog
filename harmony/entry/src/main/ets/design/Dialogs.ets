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

import { promptAction } from '@kit.ArkUI';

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
