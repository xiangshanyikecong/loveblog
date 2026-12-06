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

import { computed, ref } from "vue";
import {
  deletePushSubscription,
  fetchPushPublicKey,
  fetchPushSubscriptions,
  markNotificationRead,
  savePushSubscription
} from "./api";
import { t } from "../locales";

const installPromptEvent = ref(null);
const isInstalled = ref(false);
const serviceWorkerReady = ref(false);
const pushPermission = ref("default");
const hasPushSubscription = ref(false);
const pushServerEnabled = ref(false);
const pushBusy = ref(false);

const canInstallApp = computed(() => Boolean(installPromptEvent.value) && !isInstalled.value);
const pushSupported = computed(
  () =>
    typeof window !== "undefined" &&
    "serviceWorker" in navigator &&
    "PushManager" in window &&
    "Notification" in window
);

let initialized = false;
let routerRef = null;
const handledNotificationIds = new Set();

function detectInstalled() {
  if (typeof window === "undefined") {
    return false;
  }
  return window.matchMedia("(display-mode: standalone)").matches || window.navigator.standalone === true;
}

function urlBase64ToUint8Array(base64String) {
  const padding = "=".repeat((4 - (base64String.length % 4)) % 4);
  const base64 = `${base64String}${padding}`.replace(/-/g, "+").replace(/_/g, "/");
  const raw = window.atob(base64);
  return Uint8Array.from([...raw].map((ch) => ch.charCodeAt(0)));
}

async function getRegistration() {
  if (!("serviceWorker" in navigator)) {
    throw new Error(t("pwa.swUnsupported"));
  }
  // 开发模式刻意不注册 sw.js（见 initPwa）：此时 navigator.serviceWorker.ready
  // 会永远挂起，必须立刻报错，让推送按钮及时恢复可用而不是卡在 pushBusy。
  if (!import.meta.env.PROD) {
    throw new Error(t("pwa.swDisabledInDev"));
  }
  const registration = await navigator.serviceWorker.ready;
  serviceWorkerReady.value = true;
  return registration;
}

async function consumeNotificationId(nid, route) {
  if (!nid || handledNotificationIds.has(nid)) {
    return;
  }
  handledNotificationIds.add(nid);
  try {
    await markNotificationRead(nid);
  } catch {
    // Ignore failures here: push clicks should still navigate even if read sync fails.
  }

  if (routerRef && route?.query?._nid) {
    const nextQuery = { ...route.query };
    delete nextQuery._nid;
    routerRef.replace({ path: route.path, query: nextQuery, hash: route.hash }).catch(() => {});
  }
}

async function syncBrowserSubscription() {
  if (!pushSupported.value) {
    serviceWorkerReady.value = false;
    hasPushSubscription.value = false;
    return;
  }

  pushPermission.value = window.Notification.permission;
  const registration = await getRegistration();
  const subscription = await registration.pushManager.getSubscription();
  hasPushSubscription.value = Boolean(subscription);
}

function subscriptionPayload(subscription) {
  const json = subscription.toJSON();
  return {
    endpoint: json.endpoint,
    expiration_time: json.expirationTime ?? null,
    keys: {
      p256dh: json.keys?.p256dh || "",
      auth: json.keys?.auth || ""
    },
    user_agent: window.navigator.userAgent
  };
}

/**
 * 把浏览器里已经存在的推送订阅补登记给服务端。
 *
 * 两种时序会让「浏览器有订阅、服务端没有记录」：
 * 1. 从备份恢复到空库——出于安全，归档里的 push 凭据行一律不导入（见
 *    server/app/api/v1/export.py），Android 会在启动时重发 FCM token，web 端
 *    此前只能等用户关掉再打开推送，期间界面显示已开启而推送其实永久失效；
 * 2. 换账号后浏览器仍保留上一个账号的订阅——服务端按归属保护拒绝改绑（409），
 *    新账号从此收不到推送。
 *
 * 归属保护保持不变：本地订阅被服务端判为「属于其它账号」时，注销它并为当前账号
 * 申请一个全新的订阅，而不是把别人的 endpoint 抢过来。
 * 任何网络/未登录错误都不会注销本地订阅。
 */
export async function ensureBrowserSubscriptionRegistered() {
  if (!pushSupported.value) {
    return false;
  }

  let registration;
  let subscription;
  try {
    registration = await getRegistration();
    subscription = await registration.pushManager.getSubscription();
  } catch {
    // 开发模式不注册 Service Worker，推送本就不起作用。
    return false;
  }

  hasPushSubscription.value = Boolean(subscription);
  if (!subscription || window.Notification?.permission !== "granted") {
    return false;
  }

  const endpoint = subscription.toJSON()?.endpoint;
  try {
    const list = await fetchPushSubscriptions();
    if ((list?.items || []).some((item) => item.endpoint === endpoint)) {
      return false;
    }
  } catch {
    // 未登录 / 网络异常：保持现状，绝不能因此破坏本地订阅。
    return false;
  }

  try {
    await savePushSubscription(subscriptionPayload(subscription));
    return true;
  } catch (error) {
    const detail = error?.response?.status === 409 ? error.response?.data?.detail : null;
    if (detail?.code !== "push_endpoint_owned_by_other_account") {
      return false;
    }
    await subscription.unsubscribe().catch(() => {});
    hasPushSubscription.value = false;

    const config = await fetchPushPublicKey().catch(() => null);
    if (!config?.enabled || !config?.public_key) {
      return false;
    }
    const fresh = await registration.pushManager
      .subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(config.public_key)
      })
      .catch(() => null);
    if (!fresh) {
      return false;
    }
    try {
      await savePushSubscription(subscriptionPayload(fresh));
      hasPushSubscription.value = true;
      return true;
    } catch {
      return false;
    }
  }
}

export async function initPwa(router) {
  if (initialized) {
    return;
  }
  initialized = true;
  routerRef = router || null;
  isInstalled.value = detectInstalled();

  if (typeof window === "undefined") {
    return;
  }

  window.addEventListener("beforeinstallprompt", (event) => {
    event.preventDefault();
    installPromptEvent.value = event;
  });
  window.addEventListener("appinstalled", () => {
    installPromptEvent.value = null;
    isInstalled.value = true;
  });

  // Register only in production: sw.js serves same-origin requests cache-first,
  // which in dev returns stale Vite modules after every code change and blanks
  // the page until the worker is manually unregistered.
  if ("serviceWorker" in navigator && import.meta.env.PROD) {
    try {
      await navigator.serviceWorker.register("/sw.js");
      await syncBrowserSubscription();
      navigator.serviceWorker.addEventListener("message", (event) => {
        const nid = event?.data?.nid;
        consumeNotificationId(nid, routerRef?.currentRoute?.value);
      });
    } catch {
      // Push is optional; registration failures should not block the app.
    }
  }

  if (routerRef) {
    await routerRef.isReady();
    await consumeNotificationId(routerRef.currentRoute.value?.query?._nid, routerRef.currentRoute.value);
    routerRef.afterEach((to) => {
      consumeNotificationId(to.query?._nid, to);
    });
  }
}

export async function refreshPushState() {
  if (typeof window !== "undefined" && "Notification" in window) {
    pushPermission.value = window.Notification.permission;
  }

  try {
    const data = await fetchPushPublicKey();
    pushServerEnabled.value = Boolean(data?.enabled);
  } catch {
    pushServerEnabled.value = false;
  }

  try {
    await syncBrowserSubscription();
  } catch {
    hasPushSubscription.value = false;
    return;
  }
  // 刷新状态时顺带补登记：恢复备份、换账号之后进入通知设置页即可自愈，
  // 不再需要用户手动关掉再打开推送。
  await ensureBrowserSubscriptionRegistered().catch(() => false);
}

export async function promptInstall() {
  if (!installPromptEvent.value) {
    return false;
  }
  await installPromptEvent.value.prompt();
  const choice = await installPromptEvent.value.userChoice;
  if (choice?.outcome === "accepted") {
    installPromptEvent.value = null;
  }
  return choice?.outcome === "accepted";
}

export async function enablePushNotifications() {
  if (!pushSupported.value) {
    throw new Error(t("pwa.pushUnsupported"));
  }

  pushBusy.value = true;
  try {
    const config = await fetchPushPublicKey();
    pushServerEnabled.value = Boolean(config?.enabled);
    if (!config?.enabled || !config?.public_key) {
      throw new Error(t("pwa.pushServerOff"));
    }

    // 先确认 Service Worker 注册可用，再申请系统通知权限：
    // 注册不可用（如开发模式）时直接快速失败，不弹无意义的权限框。
    const registration = await getRegistration();

    const permission =
      window.Notification.permission === "granted"
        ? "granted"
        : await window.Notification.requestPermission();
    pushPermission.value = permission;
    if (permission !== "granted") {
      throw new Error(t("pwa.permissionDenied"));
    }

    let subscription = await registration.pushManager.getSubscription();
    if (!subscription) {
      subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(config.public_key)
      });
    }

    const json = subscriptionPayload(subscription);
    await savePushSubscription(json);
    hasPushSubscription.value = true;
  } finally {
    pushBusy.value = false;
  }
}

export async function disablePushNotifications() {
  if (!pushSupported.value) {
    return;
  }

  pushBusy.value = true;
  try {
    const registration = await getRegistration();
    const subscription = await registration.pushManager.getSubscription();
    if (subscription) {
      await deletePushSubscription({ endpoint: subscription.endpoint }).catch(() => {});
      await subscription.unsubscribe().catch(() => {});
    }
    hasPushSubscription.value = false;
  } finally {
    pushBusy.value = false;
  }
}

export function usePwa() {
  return {
    canInstallApp,
    hasPushSubscription,
    isInstalled,
    pushBusy,
    pushPermission,
    pushServerEnabled,
    pushSupported
  };
}
