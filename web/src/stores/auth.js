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
import { fetchMe, logoutApi, setUnauthorizedHandler } from "../lib/api";
import { wipeOfflineData } from "../lib/offline/db";
import { disposeListenPlayer } from "./listenPlayer";

const LOGOUT_PENDING_KEY = "love_logout_pending";
const logoutWasPending = localStorage.getItem(LOGOUT_PENDING_KEY) === "true";
const isAuth = ref(!logoutWasPending && localStorage.getItem("love_is_auth") === "true");
const currentUserRole = ref(logoutWasPending ? "" : (localStorage.getItem("love_role") || ""));
let initPromise = null;
let pendingLogoutPromise = null;
let unauthorizedHandlerBound = false;
let onlineRetryBound = false;
let authGeneration = 0;

function hasPendingLogout() {
  return localStorage.getItem(LOGOUT_PENDING_KEY) === "true";
}

function completePendingLogout() {
  localStorage.removeItem(LOGOUT_PENDING_KEY);
}

/**
 * 通知 Service Worker 清空运行时缓存（私有只读快照 + 图片）。
 *
 * 只走 `navigator.serviceWorker.controller` 会漏掉一种常见时序：页面在后台
 * 刚打开、worker 还没接管当前标签页（controller 为 null）时用户登出，消息
 * 发不出去，上一个账号的私有 JSON 就留在共享电脑的缓存里。拿不到 controller
 * 时退回注册表的 active worker；清库消息本身是幂等的，多发一次没有副作用。
 */
function notifyServiceWorkerClearCache() {
  // navigator 在 Node 20 及以下不存在，测试环境按缺失处理。
  if (typeof navigator === "undefined" || !navigator.serviceWorker) return;
  const message = { type: "LOVE_CLEAR_OFFLINE_CACHE" };
  if (navigator.serviceWorker.controller) {
    navigator.serviceWorker.controller.postMessage(message);
    return;
  }
  Promise.resolve(navigator.serviceWorker.getRegistration?.())
    .then((registration) => registration?.active?.postMessage(message))
    .catch(() => {});
}

export function useAuth() {
  async function initAuth() {
    if (initPromise) {
      return initPromise;
    }

    if (hasPendingLogout()) {
      clearAuthState({ disposeResources: true });
      initPromise = retryPendingLogout().then(() => false).finally(() => {
        initPromise = null;
      });
      return initPromise;
    }

    const generation = authGeneration;
    initPromise = fetchMe()
      .then((user) => {
        if (generation !== authGeneration || hasPendingLogout()) {
          return false;
        }
        if (user?.uid) {
          localStorage.setItem("love_uid", user.uid);
          localStorage.setItem("love_outbox_uid", user.uid);
        }
        setAuthToken("legacy", user.role);
        return true;
      })
      .catch((error) => {
        // The response interceptor clears a genuinely expired session. A
        // transient network/5xx failure must not silently log the user out.
        if (generation === authGeneration && error?.response?.status === 401) {
          clearAuthState();
        }
        // 非 401 的失败（离线、5xx）不能清 love_uid：它同时是聊天草稿的
        // 分 key，清掉会让该账号的草稿被当成匿名内容存取，恢复网络后也读不
        // 回来。换账号的清理由 LoginView.completeLogin 负责（登录成功即清），
        // 那条路径才有"确定换了人"的依据。
        return generation === authGeneration ? isAuth.value : false;
      })
      .finally(() => {
        initPromise = null;
      });

    return initPromise;
  }

  function setAuthToken(newToken, role, { newSession = false } = {}) {
    if (!newToken) {
      clearAuthState();
      return;
    }
    if (newSession) {
      authGeneration += 1;
      disposeListenPlayer();
      completePendingLogout();
    }
    isAuth.value = true;
    currentUserRole.value = role || "";
    localStorage.setItem("love_is_auth", "true");
    if (role) {
      localStorage.setItem("love_role", role);
    }
  }

  function clearAuthState({ disposeResources = true } = {}) {
    authGeneration += 1;
    if (disposeResources) {
      disposeListenPlayer();
    }
    isAuth.value = false;
    currentUserRole.value = "";
    localStorage.removeItem("love_is_auth");
    localStorage.removeItem("love_role");
    localStorage.removeItem("love_uid");
    // 离线队列的归属 key 单独维护（见 LoginView.completeLogin 的说明）。
    localStorage.removeItem("love_outbox_uid");
    // 按账号隔离的本地草稿（聊天/编辑器）一并清除，共享电脑不留前任账号内容。
    try {
      const keys = Object.keys(localStorage);
      for (const key of keys) {
        if (key.startsWith("love_cottage_chat_draft_v1:")) {
          localStorage.removeItem(key);
        }
      }
    } catch (_) {
      // 存储不可用时静默跳过。
    }
    // 隐私边界：登出即清空本机离线数据（草稿/写队列/只读快照）与 SW
    // 运行时缓存，覆盖共享电脑场景。存储不可用时静默跳过。
    wipeOfflineData().catch(() => {});
    notifyServiceWorkerClearCache();
  }

  async function logout() {
    // Stop user-bound resources immediately. The server request can still be
    // slow or fail while offline, but old audio and authenticated sockets must
    // never survive a local logout/account switch.
    localStorage.setItem(LOGOUT_PENDING_KEY, "true");
    clearAuthState({ disposeResources: true });
    return retryPendingLogout();
  }

  async function prepareForLogin() {
    // A delayed logout response can clear a newly-issued session cookie. Wait
    // until any logout attempt has settled before creating the next session.
    if (pendingLogoutPromise || hasPendingLogout()) {
      return retryPendingLogout();
    }
    return true;
  }

  function retryPendingLogout() {
    if (!hasPendingLogout()) return Promise.resolve(true);
    if (pendingLogoutPromise) return pendingLogoutPromise;

    pendingLogoutPromise = logoutApi()
      .then(() => {
        completePendingLogout();
        return true;
      })
      .catch((error) => {
        // An expired/missing session is already logged out server-side.
        if (error?.response?.status === 401) {
          completePendingLogout();
          return true;
        }
        return false;
      })
      .finally(() => {
        pendingLogoutPromise = null;
      });
    return pendingLogoutPromise;
  }

  const isPartnerUser = computed(() => ["PartnerA", "PartnerB"].includes(currentUserRole.value));
  const canManageContent = computed(() => isAuth.value && isPartnerUser.value);

  if (!unauthorizedHandlerBound) {
    setUnauthorizedHandler(clearAuthState);
    unauthorizedHandlerBound = true;
  }

  if (!onlineRetryBound && typeof window !== "undefined") {
    window.addEventListener("online", () => {
      if (hasPendingLogout()) void retryPendingLogout();
    });
    onlineRetryBound = true;
  }

  return {
    token: computed(() => isAuth.value ? "legacy" : ""), // Some components might check token.value
    currentUserRole,
    isPartnerUser,
    canManageContent,
    initAuth,
    prepareForLogin,
    setAuthToken,
    logout
  };
}
