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

import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("./api", () => ({
  deletePushSubscription: vi.fn(async () => {}),
  fetchPushPublicKey: vi.fn(async () => ({ enabled: true, public_key: "pk" })),
  markNotificationRead: vi.fn(async () => {}),
  savePushSubscription: vi.fn(async () => {}),
}));

const { enablePushNotifications, usePwa } = await import("./pwa");
const zhCN = (await import("../locales/zh-CN.json")).default;

// 模拟支持推送的浏览器环境，但 serviceWorker.ready 永不 resolve
// （开发模式刻意不注册 sw.js 时的真实形态）。
function stubPushCapableWindow() {
  vi.stubGlobal("window", {
    Notification: { permission: "granted" },
    PushManager: function PushManager() {},
    matchMedia: () => ({ matches: false }),
  });
  vi.stubGlobal("navigator", {
    serviceWorker: { ready: new Promise(() => {}) },
  });
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("push controls without a registered service worker", () => {
  it("rejects promptly instead of hanging on serviceWorker.ready in dev builds", async () => {
    stubPushCapableWindow();

    const { pushBusy } = usePwa();
    await expect(enablePushNotifications()).rejects.toThrow(zhCN.pwa.swDisabledInDev);
    expect(pushBusy.value).toBe(false);
  });

  it("does not request notification permission when registration is unavailable", async () => {
    const requestPermission = vi.fn(async () => "granted");
    vi.stubGlobal("window", {
      Notification: { permission: "default", requestPermission },
      PushManager: function PushManager() {},
      matchMedia: () => ({ matches: false }),
    });
    vi.stubGlobal("navigator", {
      serviceWorker: { ready: new Promise(() => {}) },
    });

    await expect(enablePushNotifications()).rejects.toThrow(zhCN.pwa.swDisabledInDev);
    expect(requestPermission).not.toHaveBeenCalled();
  });
});
