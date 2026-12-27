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

export const RADIUS_CARD: number = 22;
export const RADIUS_FIELD: number = 14;
export const RADIUS_SMALL: number = 12;
export const PAGE_PADDING: number = 16;
export const CARD_SHADOW_COLOR: string = '#0F2E2228';
export const GRADIENT_START_ANGLE: number = 135;
export const BODY_FONT_SIZE: number = 15;
export const CAPTION_FONT_SIZE: number = 12;
export const TITLE_FONT_SIZE: number = 20;

export const TINT_PRIMARY: string = '#1AB44A6F';
export const TINT_ROSE: string = '#1AF25C85';
export const TINT_MINT: string = '#1F4FB99A';
export const TINT_LAVENDER: string = '#1F9280EC';
export const TINT_PEACH: string = '#1FF58F73';
export const TINT_GOLD: string = '#1FC99A35';
export const TINT_SECONDARY: string = '#148A737E';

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

function normalizedIconName(name: string): string {
  let raw = name;
  while (raw.length > 0 && raw.charCodeAt(raw.length - 1) === 0xFE0F) {
    raw = raw.slice(0, -1);
  }
  if (raw === '🔒') return 'lock';
  if (raw === '🔓') return 'lock-open';
  if (raw === '🔐') return 'vault';
  if (raw === '💬') return 'message';
  if (raw === '📍') return 'map-pin';
  if (raw === '✨') return 'sparkles';
  if (raw === '✕') return 'close';
  if (raw === '🖼') return 'image';
  if (raw === '♥' || raw === '❤' || raw === '💝' || raw === '🥰') return 'heart';
  if (raw === '🎟') return 'ticket';
  if (raw === '🎁') return 'gift';
  if (raw === '🔔') return 'bell';
  if (raw === '🔍') return 'search';
  if (raw === '✅') return 'check-circle';
  if (raw === '⭕' || raw === '◯' || raw === '●' || raw === '⚫' || raw === '🔵') return 'circle';
  if (raw === '🗓' || raw === '📅') return 'calendar';
  if (raw === '★') return 'star';
  if (raw === '⏳') return 'hourglass';
  if (raw === '⏰') return 'alarm';
  if (raw === '🖌') return 'brush';
  if (raw === '🎨') return 'palette';
  if (raw === '❌') return 'x-circle';
  if (raw === '🃏') return 'cards';
  if (raw === '🧩') return 'puzzle';
  if (raw === '🛡') return 'shield';
  if (raw === '📖') return 'book-open';
  if (raw === '🏆') return 'trophy';
  if (raw === '📺') return 'tv';
  if (raw === '🎮') return 'gamepad';
  if (raw === '💰') return 'wallet';
  if (raw === '🗺') return 'map';
  if (raw === '🌸') return 'flower';
  if (raw === '💓') return 'heartbeat';
  if (raw === '🎙') return 'mic';
  if (raw === '😘' || raw === '😄') return 'smile';
  if (raw === '😝') return 'laugh';
  if (raw === '👍') return 'thumbs-up';
  if (raw === '🤝') return 'handshake';
  if (raw === '😭' || raw === '😢') return 'sad';
  if (raw === '🎉') return 'sparkles';
  if (raw === '🤔') return 'think';
  if (raw === '🎵') return 'music';
  if (raw === '⏸') return 'pause';
  if (raw === '🗑') return 'trash';
  if (raw === '🌤') return 'cloud-sun';
  if (raw === '💌' || raw === '📮' || raw === '✉') return 'mail';
  if (raw === '🎧') return 'headphones';
  if (raw === '📊') return 'chart';
  if (raw === '👋') return 'hand';
  if (raw === '👆') return 'hand-tap';
  if (raw === '🏠') return 'home';
  if (raw === '📝') return 'edit';
  if (raw === '🏡') return 'leaf';
  if (raw === '📡') return 'wifi-off';
  if (raw === '🎬') return 'clapper';
  if (raw === '🕘' || raw === '🕰') return 'history';
  if (raw === '📜') return 'scroll';
  if (raw === '📦') return 'package';
  if (raw === '⏱') return 'timer';
  if (raw === '👑') return 'crown';
  if (raw === '⏮') return 'skip-back';
  if (raw === '⏭') return 'skip-forward';
  if (raw === '🎼') return 'lyrics';
  if (raw === '😌') return 'calm';
  if (raw === '🥺') return 'moon';
  if (raw === '😠') return 'angry';
  if (raw === '🌿') return 'leaf';
  if (raw === '⚠') return 'alert-triangle';
  if (raw === '🙈') return 'eye-off';
  if (raw === '⌃') return 'chevron-up';
  if (raw === '⌄') return 'chevron-down';
  if (raw === '🔖') return 'bookmark';
  if (raw === '▶') return 'play';
  if (raw === '＋') return 'plus';
  if (raw === '⊖') return 'minus-circle';
  if (raw === '›') return 'chevron-right';
  if (raw === '‹') return 'chevron-left';
  if (raw === '⋯') return 'more';
  return raw;
}

function resolveIconPath(name: string): string {
  const key = normalizedIconName(name);
  if (key === 'home') return 'M3.5 10.5 12 3.5l8.5 7V20a1 1 0 0 1-1 1h-5v-6.5h-5V21h-5a1 1 0 0 1-1-1z';
  if (key === 'calendar') {
    return 'M5 5h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2zM16 3v4M8 3v4M3 10.5h18';
  }
  if (key === 'article' || key === 'file-text') {
    return 'M6.5 3.5h8l5 5V20a1 1 0 0 1-1 1H6.5a1 1 0 0 1-1-1V4.5a1 1 0 0 1 1-1zM14.5 3.5v5h5M9 12h6M9 16h4';
  }
  if (key === 'book-open') {
    return 'M3.5 5.5c3-1 6-.8 8.5.8 2.5-1.6 5.5-1.8 8.5-.8v13c-3-1-6-.8-8.5.8-2.5-1.6-5.5-1.8-8.5-.8zM12 6.3v13';
  }
  if (key === 'image') {
    return 'M4.5 4.5h15a1 1 0 0 1 1 1v13a1 1 0 0 1-1 1h-15a1 1 0 0 1-1-1v-13a1 1 0 0 1 1-1zM8.5 9.5a1.2 1.2 0 1 0 0-2.4 1.2 1.2 0 0 0 0 2.4zM20 15.5l-4.5-4.5L6 20';
  }
  if (key === 'leaf') {
    return 'M4.5 19.5c-.5-7.5 4.5-13.5 15-15 0 10-5.5 15-14 15zM4.5 19.5c4-4.5 8-7.5 12.5-10';
  }
  if (key === 'search') return 'M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM20 20l-4-4';
  if (key === 'bell') return 'M6 17h12l-1.5-2.5V10a4.5 4.5 0 0 0-9 0v4.5zM10 20a2 2 0 0 0 4 0';
  if (key === 'more') return 'M5 12h.01M12 12h.01M19 12h.01';
  if (key === 'heart') return 'M12 20.5S4 15.5 4 9.5A4.5 4.5 0 0 1 12 6.5 4.5 4.5 0 0 1 20 9.5c0 6-8 11-8 11z';
  if (key === 'heartbeat') return 'M3 12h4l2-5 4 10 2-5h6';
  if (key === 'sparkles') {
    return 'M12 3l1.6 4.4L18 9l-4.4 1.6L12 15l-1.6-4.4L6 9l4.4-1.6zM18.5 14l.8 2.2 2.2.8-2.2.8-.8 2.2-.8-2.2-2.2-.8 2.2-.8zM5 15l.6 1.6 1.6.6-1.6.6L5 20l-.6-1.6-1.6-.6 1.6-.6z';
  }
  if (key === 'close') return 'M6 6l12 12M18 6 6 18';
  if (key === 'chevron-left') return 'M15 5l-7 7 7 7';
  if (key === 'chevron-right') return 'M9 5l7 7-7 7';
  if (key === 'chevron-up') return 'M6 15l6-6 6 6';
  if (key === 'chevron-down') return 'M6 9l6 6 6-6';
  if (key === 'lock') {
    return 'M6 10h12a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1zM8 10V7a4 4 0 0 1 8 0v3';
  }
  if (key === 'lock-open') {
    return 'M6 10h12a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1zM8 10V7a4 4 0 0 1 7.5-2';
  }
  if (key === 'vault') {
    return 'M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1zM12 8.5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7zM12 8.5V7M6 9h1M17 15h1';
  }
  if (key === 'message') {
    return 'M4.5 5h15a1 1 0 0 1 1 1v9.5a1 1 0 0 1-1 1H9.5L5 20v-3.5h-.5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z';
  }
  if (key === 'map-pin') {
    return 'M12 21s7-6.1 7-12a7 7 0 1 0-14 0c0 5.9 7 12 7 12zM12 11.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5z';
  }
  if (key === 'gift') {
    return 'M20 12v9a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1v-9M2.5 7.5h19V12h-19zM12 7.5V22M12 7.5H7.5a2.5 2.5 0 0 1 0-5C11 2.5 12 7.5 12 7.5zM12 7.5h4.5a2.5 2.5 0 0 0 0-5C13 2.5 12 7.5 12 7.5z';
  }
  if (key === 'ticket') return 'M4 7h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4zM9 7v10M14 7v2M14 15v2';
  if (key === 'check-circle') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8 12.5l2.5 2.5L16 9.5';
  }
  if (key === 'x-circle') return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM9 9l6 6M15 9l-6 6';
  if (key === 'circle') return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z';
  if (key === 'star') {
    return 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9z';
  }
  if (key === 'hourglass') {
    return 'M6 3h12M6 21h12M7 3v4c0 2 5 5 5 5s5-3 5-5V3M7 21v-4c0-2 5-5 5-5s5 3 5 5v4';
  }
  if (key === 'clock') return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 7v5l3.2 2';
  if (key === 'alarm') {
    return 'M12 5a7.5 7.5 0 1 0 0 15 7.5 7.5 0 0 0 0-15zM12 9v3.5l2.5 1.5M5 3.5 2.5 6M19 3.5 21.5 6M7.5 20l-1.5 1.5M16.5 20l1.5 1.5';
  }
  if (key === 'brush') {
    return 'M4.5 19.5c2.5 0 4-1 4-3s2-3 3-2 1 3-1 4-4 1-6 1zM11.5 14.5 18 8a2.1 2.1 0 0 0-3-3l-6.5 6.5';
  }
  if (key === 'palette') {
    return 'M12 3a9 9 0 1 0 0 18c1.5 0 2-.8 2-1.6 0-1.8-1-2.4-1-3.4 0-1 .8-1.5 2-1.5h2.2A3.8 3.8 0 0 0 21 10.7 8.5 8.5 0 0 0 12 3zM7.5 10h.01M10 6.8h.01M14 6.8h.01M16.5 10h.01';
  }
  if (key === 'shield' || key === 'shield-check') {
    const base = 'M12 3l8 3v6c0 4.8-3.3 7.8-8 9-4.7-1.2-8-4.2-8-9V6z';
    return key === 'shield' ? base : base + 'M8.5 12l2.5 2.5 4.5-5';
  }
  if (key === 'trophy') {
    return 'M8 4h8v4.5a4 4 0 0 1-8 0zM8 6H4.5v1.5a3 3 0 0 0 3 3M16 6h3.5v1.5a3 3 0 0 1-3 3M12 12.5V17M8.5 21h7M10 17h4v4h-4z';
  }
  if (key === 'tv') {
    return 'M4 6.5h16a1 1 0 0 1 1 1v9.5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V7.5a1 1 0 0 1 1-1zM8 21h8M12 18v3';
  }
  if (key === 'gamepad') {
    return 'M7.5 7.5h9a4 4 0 0 1 3.9 3.2l.8 4.4a2 2 0 0 1-3.4 1.6l-1.8-1.7H8l-1.8 1.7A2 2 0 0 1 2.8 15l.8-4.4a4 4 0 0 1 3.9-3.2zM8 10v4M6 12h4M16 11h.01M18.5 13h.01';
  }
  if (key === 'wallet') {
    return 'M4.5 7h15a1 1 0 0 1 1 1v11a1 1 0 0 1-1 1h-15a1 1 0 0 1-1-1V8a1 1 0 0 1 1-1zM3.5 8.5l13-4.5a1 1 0 0 1 1.3.6l.7 2.4M16 13.5h3.5v3H16a1.5 1.5 0 0 1 0-3z';
  }
  if (key === 'map') {
    return 'M3.5 6l5.5-2 6 2 5.5-2v14l-5.5 2-6-2-5.5 2zM9 4v14M15 6v14';
  }
  if (key === 'droplet') return 'M12 3s6 6.4 6 11a6 6 0 0 1-12 0c0-4.6 6-11 6-11z';
  if (key === 'flower') {
    return 'M12 8a2 2 0 1 0 0 4 2 2 0 0 0 0-4zM12 8V5M12 16v3M8 12H5M16 12h3M9.2 9.2 7 7M14.8 9.2 17 7M9.2 14.8 7 17M14.8 14.8 17 17';
  }
  if (key === 'mic') {
    return 'M9 5a3 3 0 0 1 6 0v7a3 3 0 0 1-6 0zM5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3M8.5 21h7';
  }
  if (key === 'mail') {
    return 'M4 5.5h16a1 1 0 0 1 1 1V18a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6.5a1 1 0 0 1 1-1zM3.5 7l8.5 6.5L20.5 7';
  }
  if (key === 'headphones') {
    return 'M4 14v-2a8 8 0 0 1 16 0v2M4 14h4v6H5a1 1 0 0 1-1-1zM20 14h-4v6h3a1 1 0 0 0 1-1z';
  }
  if (key === 'chart') return 'M4 20V4M4 20h16M8 16v-4M12 16V8M16 16v-6M20 16V6';
  if (key === 'hand' || key === 'hand-tap') {
    return 'M8 13V5.5a1.5 1.5 0 0 1 3 0V11M11 11V4.5a1.5 1.5 0 0 1 3 0V11M14 11V5.5a1.5 1.5 0 0 1 3 0V13M17 9.5a1.5 1.5 0 0 1 3 0V14a7 7 0 0 1-7 7h-1.5a7 7 0 0 1-5.5-2.7L3.4 14a1.6 1.6 0 0 1 2.4-2L8 14';
  }
  if (key === 'edit') return 'M4 20h4L19.5 8.5a2.1 2.1 0 0 0-3-3L5 17zM14.5 7.5l2 2';
  if (key === 'wifi-off') {
    return 'M3 3l18 18M8.5 15.5a5 5 0 0 1 7 0M5.5 12a10 10 0 0 1 13 0M2.5 8.5a15 15 0 0 1 19 0M12 19h.01';
  }
  if (key === 'clapper') {
    return 'M4 8h16v11a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1zM4 8l1-3 15 2-1 3M8 5.5l2.5 2.5M13 6l2.5 2.5M18 6.5l2.5 2';
  }
  if (key === 'history') {
    return 'M4 12a8 8 0 1 0 2.3-5.6L4 8.5M4 4v4.5h4.5M12 8v4.5l3 1.8';
  }
  if (key === 'scroll') {
    return 'M6 4h13a1 1 0 0 1 1 1v13a2 2 0 0 1-2 2H6a2 2 0 0 1 0-4h12M6 4a2 2 0 0 0-2 2v13M9 8h7M9 12h5';
  }
  if (key === 'package') {
    return 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9M8 5.2l8 4.6';
  }
  if (key === 'timer') return 'M9 2h6M12 6v2M12 6a8 8 0 1 0 0 16 8 8 0 0 0 0-16zM12 10v4l2.5 1.5';
  if (key === 'crown') return 'M4 18h16M4 18l-1-9 5 4 4-7 4 7 5-4-1 9';
  if (key === 'skip-back') return 'M6 5v14M18 6l-8 6 8 6z';
  if (key === 'skip-forward') return 'M18 5v14M6 6l8 6-8 6z';
  if (key === 'music') {
    return 'M9 17V5l10-2v12M9 17a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0zM19 15a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0z';
  }
  if (key === 'lyrics') {
    return 'M4 6h10M4 11h10M4 16h6M16 17V7l4-1v10M16 17a2 2 0 1 1-4 0 2 2 0 0 1 4 0z';
  }
  if (key === 'smile') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8.5 9.5h.01M15.5 9.5h.01M8.5 14a4 4 0 0 0 7 0';
  }
  if (key === 'laugh') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8.5 8.5l2 1.5M15.5 8.5l-2 1.5M8 14.5c1.5 2.5 6.5 2.5 8 0';
  }
  if (key === 'calm') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8.5 9.5h.01M15.5 9.5h.01M9 15h6';
  }
  if (key === 'sad') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8.5 9.5h.01M15.5 9.5h.01M8.5 16a4 4 0 0 1 7 0';
  }
  if (key === 'angry') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8 9.5l2 1M16 9.5l-2 1M8.5 16a4 4 0 0 1 7 0';
  }
  if (key === 'moon') return 'M20 14.5A8 8 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5z';
  if (key === 'cloud-sun') {
    return 'M7.5 17.5a4 4 0 0 1-.5-8 5.5 5.5 0 0 1 10.5 1.5 3.5 3.5 0 0 1-.5 6.5zM17.5 4v1.5M20.5 5.5l-1 1M22 9h-1.5M14.5 5.5l1-1';
  }
  if (key === 'alert-triangle') return 'M12 3.5 21 20H3zM12 9v5M12 17h.01';
  if (key === 'eye-off') {
    return 'M3 3l18 18M10.6 5.2A10 10 0 0 1 12 5c5 0 9 7 9 7a16 16 0 0 1-2.7 3.5M6.5 7.2A16 16 0 0 0 3 12s4 7 9 7c1.4 0 2.7-.4 3.8-1M9.9 9.9a3 3 0 0 0 4.2 4.2';
  }
  if (key === 'bookmark') return 'M6 4h12v17l-6-4-6 4z';
  if (key === 'play') return 'M8 5l11 7-11 7z';
  if (key === 'pause') return 'M8 5v14M16 5v14';
  if (key === 'plus') return 'M12 5v14M5 12h14';
  if (key === 'minus-circle') return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8 12h8';
  if (key === 'trash') return 'M4 7h16M9 7V4h6v3M6.5 7l1 13h9l1-13M10 11v5M14 11v5';
  if (key === 'cards') return 'M7 7h11a1 1 0 0 1 1 1v11a1 1 0 0 1-1 1H7a1 1 0 0 1-1-1V8a1 1 0 0 1 1-1zM4.5 15.5 4 7a2 2 0 0 1 2-2h9';
  if (key === 'puzzle') {
    return 'M10 3.5h4v3a1.5 1.5 0 1 0 3 0v-3h3v4h-3a1.5 1.5 0 1 0 0 3h3v4h-4v3a1.5 1.5 0 1 1-3 0v-3h-3v-4h3a1.5 1.5 0 1 0 0-3h-3z';
  }
  if (key === 'thumbs-up') {
    return 'M7 10.5 10.5 4c1.5 0 2 1.2 2 2.5V10h5a1.5 1.5 0 0 1 1.5 1.8l-1 6A2 2 0 0 1 16 19H7zM7 10.5H3.5V19H7';
  }
  if (key === 'handshake') {
    return 'M3.5 12.5l4.5-4 3.5 2.5 3.5-2.5 5.5 4M7.5 14.5l2 2M10.5 17l2 2M13.5 18.5l2-2M16.5 15l2-2';
  }
  if (key === 'think') {
    return 'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM8.5 9.5h.01M15.5 9.5h.01M9 15c1-1.2 5-1.2 6 0';
  }
  if (key === 'send') return 'M3.5 11.5 21 4l-6 17-4-7zM11 14l4-4';
  if (key === 'settings') return 'M4 6h10M18 6h2M4 12h2M10 12h10M4 18h7M15 18h5M14 4v4M8 10v4M12 16v4';
  if (key === 'logout') return 'M10 4H5a1 1 0 0 0-1 1v14a1 1 0 0 0 1 1h5M14 8l4 4-4 4M18 12H9';
  if (key === 'server') return 'M4 4h16v6H4zM4 14h16v6H4zM7 7h.01M7 17h.01';
  if (key === 'check') return 'M5 12.5l4.5 4.5L19 7';
  if (key === 'grid') return 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z';
  if (key === 'clock-alarm') return 'M12 5a7.5 7.5 0 1 0 0 15 7.5 7.5 0 0 0 0-15zM12 9v3.5l2.5 1.5';
  return '';
}

const FALLBACK_ICON_PATH = 'M12 4a8 8 0 1 0 0 16 8 8 0 0 0 0-16zM9.5 9.5h.01M14.5 9.5h.01M9 14.5h6';

export function iconPath(name: string): string {
  const path = resolveIconPath(name);
  return path.length > 0 ? path : FALLBACK_ICON_PATH;
}

export function hasIcon(name: string): boolean {
  return resolveIconPath(name).length > 0;
}

export function moodIconName(mood: string): string {
  if (mood === '开心') return 'smile';
  if (mood === '幸福') return 'heart';
  if (mood === '平静') return 'calm';
  if (mood === '想你') return 'moon';
  if (mood === '难过') return 'sad';
  if (mood === '生气') return 'angry';
  return 'message';
}

export function moodTone(mood: string): string {
  if (mood === '开心') return 'peach';
  if (mood === '幸福') return 'rose';
  if (mood === '平静') return 'mint';
  if (mood === '想你') return 'lavender';
  if (mood === '难过') return 'secondary';
  if (mood === '生气') return 'primary';
  return 'secondary';
}

export function gameIconName(game: string): string {
  if (game === 'gomoku') return 'circle';
  if (game === 'tictactoe') return 'x-circle';
  if (game === 'reversi') return 'circle';
  if (game === 'memory') return 'cards';
  if (game === 'linklink') return 'puzzle';
  if (game === 'draw') return 'brush';
  if (game === 'canvas') return 'palette';
  if (game === 'stats') return 'trophy';
  return 'gamepad';
}

function toneForeground(tone: string): ResourceColor {
  if (tone === 'mint') return $r('app.color.love_mint');
  if (tone === 'lavender') return $r('app.color.love_lavender');
  if (tone === 'rose') return $r('app.color.love_rose');
  if (tone === 'peach') return $r('app.color.love_peach');
  if (tone === 'secondary') return $r('app.color.love_secondary');
  if (tone === 'gold') return $r('app.color.love_gold');
  if (tone === 'silver') return $r('app.color.love_silver');
  if (tone === 'bronze') return $r('app.color.love_bronze');
  return $r('app.color.love_primary');
}

function toneBackground(tone: string): string {
  if (tone === 'mint') return TINT_MINT;
  if (tone === 'lavender') return TINT_LAVENDER;
  if (tone === 'rose') return TINT_ROSE;
  if (tone === 'peach') return TINT_PEACH;
  if (tone === 'secondary') return TINT_SECONDARY;
  if (tone === 'gold' || tone === 'silver' || tone === 'bronze') return TINT_GOLD;
  return TINT_PRIMARY;
}

@Component
export struct AppIcon {
  @Prop name: string = 'sparkles';
  @Prop iconSize: number = 20;
  @Prop color: ResourceColor = $r('app.color.love_secondary');
  @Prop strokeWidth: number = 1.8;
  @Prop filled: boolean = false;

  build() {
    Shape() {
      Path({ commands: iconPath(this.name) })
        .fill(this.filled ? this.color : Color.Transparent)
        .stroke(this.color)
        .strokeWidth(this.strokeWidth)
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
    }
    .viewPort({ x: 0, y: 0, width: 24, height: 24 })
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

@Component
export struct IconBadge {
  @Prop name: string = 'sparkles';
  @Prop tone: string = 'primary';
  @Prop boxSize: number = 40;
  @Prop iconSize: number = 20;
  @Prop filled: boolean = false;

  build() {
    Stack() {
      AppIcon({
        name: this.name,
        iconSize: this.iconSize,
        color: toneForeground(this.tone),
        strokeWidth: 1.9,
        filled: this.filled
      })
    }
    .width(this.boxSize)
    .height(this.boxSize)
    .backgroundColor(toneBackground(this.tone))
    .borderRadius(this.boxSize * 0.32)
  }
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
    .border({ width: 1, color: $r('app.color.love_outline') })
    .shadow({ radius: 14, color: CARD_SHADOW_COLOR, offsetX: 0, offsetY: 4 })
  }
}

@Component
export struct LoveSectionTitle {
  @Prop text: string = '';

  build() {
    Row({ space: 8 }) {
      Column()
        .width(3)
        .height(14)
        .borderRadius(2)
        .backgroundColor($r('app.color.love_primary'))
        .opacity(0.85)
      Text(this.text)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_secondary'))
        .letterSpacing(0.2)
        .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Center)
    .width('100%')
  }
}

@Component
export struct LovePrimaryButton {
  @Prop title: string = '';
  @Prop icon: string = '';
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
            .color($r('app.color.love_on_gradient'))
        } else if (this.icon.length > 0) {
          AppIcon({ name: this.icon, iconSize: 18, color: $r('app.color.love_on_gradient'), strokeWidth: 2 })
        }
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_on_gradient'))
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
    .opacity(this.loading || !this.usable ? 0.55 : 1)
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
  @Prop icon: string = '';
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
        } else if (this.icon.length > 0) {
          AppIcon({ name: this.icon, iconSize: 17, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
        }
        Text(this.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_primary'))
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')
    }
    .width('100%')
    .height(44)
    .backgroundColor($r('app.color.love_surface'))
    .border({ width: 1, color: $r('app.color.love_outline_strong') })
    .enabled(!(this.loading || !this.usable))
    .opacity(this.loading || !this.usable ? 0.55 : 1)
    .onClick(() => {
      if (!this.loading && this.usable) {
        this.onTap();
      }
    })
  }
}

@Component
export struct LoveFab {
  @Prop title: string = '';
  @Prop icon: string = 'plus';
  @Prop floatingMargin: number = 20;
  onTap: () => void = () => {
  };

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 6 }) {
        AppIcon({ name: this.icon, iconSize: 16, color: $r('app.color.love_on_gradient'), strokeWidth: 2.2 })
        Text(this.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_on_gradient'))
      }
      .justifyContent(FlexAlign.Center)
      .height(46)
      .padding({ left: 18, right: 20 })
      .borderRadius(23)
      .linearGradient({
        angle: GRADIENT_START_ANGLE,
        colors: [[$r('app.color.love_rose'), 0], [$r('app.color.love_peach'), 1]]
      })
    }
    .padding(0)
    .height(46)
    .margin(this.floatingMargin)
    .backgroundColor(Color.Transparent)
    .shadow({ radius: 14, color: '#40F25C85', offsetX: 0, offsetY: 5 })
    .onClick(() => {
      this.onTap();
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
  @Prop minHeight: number = 48;
  @Prop numeric: boolean = false;
  @Prop usable: boolean = true;
  @State focused: boolean = false;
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
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .letterSpacing(0.2)
      }
      if (this.multiline) {
        TextArea({ text: this.value, placeholder: this.placeholder })
          .enabled(this.usable)
          .opacity(this.usable ? 1 : 0.55)
          .fontSize(15)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_field'))
          .borderRadius(RADIUS_FIELD)
          .border({ width: 1, color: this.focused ? $r('app.color.love_primary') : $r('app.color.love_outline') })
          .padding(14)
          .constraintSize({ minHeight: this.minHeight })
          .onFocus(() => {
            this.focused = true;
          })
          .onBlur(() => {
            this.focused = false;
          })
          .onChange((value: string) => {
            this.onChange(value);
          })
      } else {
        TextInput({ text: this.value, placeholder: this.placeholder })
          .enabled(this.usable)
          .opacity(this.usable ? 1 : 0.55)
          .type(this.inputType())
          .fontSize(15)
          .fontColor($r('app.color.love_text'))
          .placeholderColor($r('app.color.love_secondary'))
          .backgroundColor($r('app.color.love_field'))
          .borderRadius(RADIUS_FIELD)
          .border({ width: 1, color: this.focused ? $r('app.color.love_primary') : $r('app.color.love_outline') })
          .height(48)
          .padding({ left: 14, right: 14 })
          .onFocus(() => {
            this.focused = true;
          })
          .onBlur(() => {
            this.focused = false;
          })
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
      Row({ space: 8 }) {
        AppIcon({ name: 'alert-triangle', iconSize: 16, color: $r('app.color.love_rose'), strokeWidth: 2 })
        Text(this.message)
          .fontSize(13)
          .fontColor($r('app.color.love_rose'))
          .lineHeight(18)
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Top)
      .width('100%')
      .padding(12)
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
      Row({ space: 8 }) {
        AppIcon({ name: 'check-circle', iconSize: 16, color: $r('app.color.love_mint'), strokeWidth: 2 })
        Text(this.message)
          .fontSize(13)
          .fontColor($r('app.color.love_mint'))
          .lineHeight(18)
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Top)
      .width('100%')
      .padding(12)
      .backgroundColor(TINT_MINT)
      .borderRadius(12)
    }
  }
}

@Component
export struct LovePill {
  @Prop text: string = '';
  @Prop tone: string = 'primary';
  @Prop icon: string = '';

  build() {
    Row({ space: this.icon.length > 0 && this.text.length > 0 ? 4 : 0 }) {
      if (this.icon.length > 0) {
        AppIcon({ name: this.icon, iconSize: 11, color: toneForeground(this.tone), strokeWidth: 2.1 })
      }
      if (this.text.length > 0) {
        Text(this.text)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(toneForeground(this.tone))
      }
    }
    .alignItems(VerticalAlign.Center)
    .padding({ left: 9, right: 9, top: 4, bottom: 4 })
    .backgroundColor(toneBackground(this.tone))
    .borderRadius(14)
  }
}

@Component
export struct LoveEmptyState {
  @Prop icon: string = 'sparkles';
  @Prop title: string = '';
  @Prop message: string = '';

  build() {
    Column({ space: 12 }) {
      Stack() {
        AppIcon({ name: this.icon, iconSize: 32, color: $r('app.color.love_pink'), strokeWidth: 1.6 })
      }
      .width(72)
      .height(72)
      .backgroundColor(TINT_PRIMARY)
      .borderRadius(24)
      Text(this.title)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
        .textAlign(TextAlign.Center)
      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .lineHeight(20)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ top: 36, bottom: 36, left: 24, right: 24 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct LoveLoadingView {
  @Prop text: string = '加载中…';

  build() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(30)
        .height(30)
        .color($r('app.color.love_primary'))
      Text(this.text)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
    }
    .width('100%')
    .padding({ top: 44, bottom: 44 })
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
    Column({ space: 14 }) {
      Stack() {
        AppIcon({ name: 'wifi-off', iconSize: 26, color: $r('app.color.love_rose'), strokeWidth: 1.7 })
      }
      .width(60)
      .height(60)
      .backgroundColor(TINT_ROSE)
      .borderRadius(20)
      Text(this.message)
        .fontSize(13)
        .fontColor($r('app.color.love_secondary'))
        .lineHeight(20)
        .textAlign(TextAlign.Center)
      if (this.showRetry) {
        Button('重试', { type: ButtonType.Capsule })
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_primary'))
          .backgroundColor($r('app.color.love_surface'))
          .border({ width: 1, color: $r('app.color.love_outline_strong') })
          .height(38)
          .padding({ left: 26, right: 26 })
          .onClick(() => {
            this.onRetry();
          })
      }
    }
    .width('100%')
    .padding(28)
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
      Stack() {
        if (this.failed) {
          AppIcon({ name: 'image', iconSize: 24, color: $r('app.color.love_secondary'), strokeWidth: 1.6 })
        } else {
          LoadingProgress()
            .width(20)
            .height(20)
            .color($r('app.color.love_primary'))
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.love_surface_muted'))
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
    Row({ space: 10 }) {
      if (this.showBack) {
        Stack() {
          AppIcon({ name: 'chevron-left', iconSize: 21, color: $r('app.color.love_text'), strokeWidth: 2.1 })
        }
        .width(36)
        .height(36)
        .backgroundColor($r('app.color.love_surface'))
        .borderRadius(18)
        .border({ width: 1, color: $r('app.color.love_outline') })
        .accessibilityText('返回')
        .onClick(() => {
          AppNav.back();
        })
      }
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(20)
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
    .height(58)
    .padding({ left: this.showBack ? 16 : 20, right: 16 })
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

  @Builder
  private iconAction(name: string, label: string, onTap: () => void) {
    Stack() {
      AppIcon({ name: name, iconSize: 19, color: $r('app.color.love_text'), strokeWidth: 1.9 })
    }
    .width(38)
    .height(38)
    .backgroundColor($r('app.color.love_surface'))
    .borderRadius(19)
    .border({ width: 1, color: $r('app.color.love_outline') })
    .accessibilityText(label)
    .onClick(() => {
      onTap();
    })
  }

  build() {
    Row({ space: 8 }) {
      Text(this.title)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.love_text'))
        .letterSpacing(0.2)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      this.iconAction('search', '搜索', () => {
        AppNav.push('pages/SearchPage');
      })
      this.iconAction('bell', '通知', () => {
        AppNav.push('pages/NotificationsPage');
      })
      Column() {
        this.iconAction('more', '更多', () => {
        })
      }
      .bindMenu(this.menuItems())
    }
    .alignItems(VerticalAlign.Center)
    .width('100%')
    .height(60)
    .padding({ left: 20, right: 14 })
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
      .fontColor(this.active ? $r('app.color.love_on_primary') : $r('app.color.love_secondary'))
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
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
    Row({ space: 3 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Text(label)
          .fontSize(13)
          .fontWeight(index === this.selected ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(index === this.selected ? $r('app.color.love_primary') : $r('app.color.love_secondary'))
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .padding({ top: 8, bottom: 8 })
          .backgroundColor(index === this.selected ? $r('app.color.love_surface') : Color.Transparent)
          .borderRadius(9)
          .shadow(index === this.selected ? {
            radius: 5,
            color: '#122E2228',
            offsetX: 0,
            offsetY: 1
          } : { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 })
          .onClick(() => {
            this.onSelect(index);
          })
      }, (label: string, index: number) => `${index}-${label}`)
    }
    .width('100%')
    .padding(4)
    .backgroundColor($r('app.color.love_surface_muted'))
    .borderRadius(12)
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
        .backgroundColor('#660C080B')
        .onClick(() => {
          this.onClose();
        })
      Column() {
        Column()
          .width(38)
          .height(4)
          .borderRadius(2)
          .backgroundColor($r('app.color.love_outline_strong'))
          .margin({ top: 10 })
        Row({ space: 12 }) {
          Text(this.title)
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.love_text'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Stack() {
            AppIcon({ name: 'close', iconSize: 17, color: $r('app.color.love_secondary'), strokeWidth: 2 })
          }
          .width(32)
          .height(32)
          .backgroundColor($r('app.color.love_surface_muted'))
          .borderRadius(16)
          .accessibilityText('关闭')
          .onClick(() => {
            this.onClose();
          })
        }
        .width('100%')
        .padding({ left: 20, right: 14, top: 8, bottom: 10 })

        Scroll() {
          Column() {
            this.content()
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 30 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height(this.sheetHeight)
      .backgroundColor($r('app.color.love_surface'))
      .borderRadius({ topLeft: 26, topRight: 26 })
      .shadow({ radius: 24, color: '#260C080B', offsetX: 0, offsetY: -6 })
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
    Column({ space: 5 }) {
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
        .padding({ left: 14, right: 14, top: 11, bottom: 11 })
        .backgroundColor($r('app.color.love_field'))
        .borderRadius(12)
        .border({ width: 1, color: $r('app.color.love_outline') })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
