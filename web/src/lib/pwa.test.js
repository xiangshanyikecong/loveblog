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
  fetchPushSubscriptions: vi.fn(async () => ({ items: [] })),
  markNotificationRead: vi.fn(async () => {}),
  savePushSubscription: vi.fn(async () => {}),
}));

const { enablePushNotifications, ensureBrowserSubscriptionRegistered, usePwa } = await import("./pwa");
const api = await import("./api");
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

describe("ensureBrowserSubscriptionRegistered", () => {
  const subscription = (endpoint) => ({
    toJSON: () => ({ endpoint, expirationTime: null, keys: { p256dh: "p", auth: "a" } }),
    unsubscribe: vi.fn(async () => true),
  });

  /** 生产模式下 getRegistration() 才会真的等 Service Worker（开发模式快速失败）。 */
  function stubRegistration(pushManager) {
    vi.clearAllMocks();
    vi.stubEnv("PROD", "true");
    vi.stubGlobal("window", {
      Notification: { permission: "granted" },
      PushManager: function PushManager() {},
      matchMedia: () => ({ matches: false }),
      atob: () => "\u0000\u0001\u0002\u0003",
      navigator: { userAgent: "test" },
    });
    vi.stubGlobal("navigator", { serviceWorker: { ready: Promise.resolve({ pushManager }) } });
  }

  it("re-registers a local subscription the server no longer knows", async () => {
    // 备份恢复到空库：归档出于安全不含 push 凭据，服务端列表里没有本地订阅。
    stubRegistration({ getSubscription: async () => subscription("https://push.example/1") });

    await expect(ensureBrowserSubscriptionRegistered()).resolves.toBe(true);
    expect(api.savePushSubscription).toHaveBeenCalledTimes(1);
    expect(api.savePushSubscription).toHaveBeenCalledWith(
      expect.objectContaining({ endpoint: "https://push.example/1" })
    );
  });

  it("does nothing when the server already has the subscription", async () => {
    stubRegistration({ getSubscription: async () => subscription("https://push.example/1") });
    api.fetchPushSubscriptions.mockResolvedValueOnce({ items: [{ endpoint: "https://push.example/1" }] });

    await expect(ensureBrowserSubscriptionRegistered()).resolves.toBe(false);
    expect(api.savePushSubscription).not.toHaveBeenCalled();
  });

  it("replaces a subscription owned by another account instead of rebinding it", async () => {
    // 换账号：服务端归属保护拒绝把别人的 endpoint 改绑到当前账号（409 + 机器可读 code）。
    const stale = subscription("https://push.example/old");
    const fresh = subscription("https://push.example/new");
    const pushManager = { getSubscription: async () => stale, subscribe: vi.fn(async () => fresh) };
    stubRegistration(pushManager);
    api.savePushSubscription.mockRejectedValueOnce({
      response: { status: 409, data: { detail: { code: "push_endpoint_owned_by_other_account" } } },
    });

    await expect(ensureBrowserSubscriptionRegistered()).resolves.toBe(true);
    expect(stale.unsubscribe).toHaveBeenCalledTimes(1);
    expect(pushManager.subscribe).toHaveBeenCalledTimes(1);
    expect(api.savePushSubscription.mock.calls.map(([payload]) => payload.endpoint)).toEqual([
      "https://push.example/old",
      "https://push.example/new",
    ]);
  });

  it("keeps the local subscription when the server call fails for other reasons", async () => {
    const local = subscription("https://push.example/1");
    stubRegistration({ getSubscription: async () => local });
    // 未登录 / 网络异常：不能顺手破坏用户已有的订阅。
    api.fetchPushSubscriptions.mockRejectedValueOnce(new Error("Network Error"));

    await expect(ensureBrowserSubscriptionRegistered()).resolves.toBe(false);
    expect(local.unsubscribe).not.toHaveBeenCalled();
    expect(api.savePushSubscription).not.toHaveBeenCalled();
  });
});
