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
// 鉴权代次必须是响应式的：`authEpoch` 是个 computed，普通 `let` 对它不是依赖，
// computed 会永远缓存第一次读到的值。那样一来 401 之后递增代次形同不存在，
// 旧账号的在途响应照样通过 `authEpoch` 检查被应用，而 `love_uid` 已被删掉，
// 那份内容就会写进匿名作用域的快照里给下一个访客读。
const authGeneration = ref(0);
// 最近一次代次变化的**原因**。只比对代次能认出"这份结果属于上一个身份"，认不出
// 上一个身份是怎么没的：主动登出、换账号、被动过期三种情况在调用方看起来一模一样，
// 而该不该告诉用户"会话已过期"恰恰取决于此（登出的人不需要被提醒他刚登出了）。
// 取值："" 还没变过 | "expired" 拦截器的 401 被动清场 | "logout" 用户主动登出
// | "login" 新会话建立（换账号）。
const authEpochReason = ref("");

function hasPendingLogout() {
  return localStorage.getItem(LOGOUT_PENDING_KEY) === "true";
}

/**
 * 这台浏览器现在还处在"登出没走完"的窗口里吗？
 *
 * 主动登出会先立 `love_logout_pending` 墓碑，再异步 `POST /v1/auth/logout`（5s 超时，
 * 失败就一直留到下次初始化重试）。这段时间里**服务端会话可能还活着**，任何新发出的
 * GET 都会带着旧 Cookie 拿到上一个账号的数据。凡是在登出之后"为当前身份重试一次"的
 * 地方都得先看这个标记，否则重试本身就是泄漏路径（见 DashboardView.reloadDashboard）。
 */
export function isLogoutPending() {
  try {
    return hasPendingLogout();
  } catch (_) {
    return false;
  }
}

/**
 * 这次请求失败该不该对用户说"会话已过期"？
 *
 * 规则收在这里而不是抄在各调用点：状态码 401 不足以证明"会话是在这次请求里过期的"。
 * 用户主动登出或换账号时代次同样会抬起来，在途请求随后回的 401 属于他自己按下的那一下，
 * 再弹"会话已过期"就是误导；待登出窗口（墓碑还在、服务端会话往往仍活着）里回来的 401
 * 更不该报过期。调用点见 `DashboardView.reloadDashboard` 的 catch。
 */
export function shouldNotifyExpiredSession({ status, epochReason: reason, logoutPending = false } = {}) {
  return status === 401 && reason === "expired" && !logoutPending;
}

/**
 * 身份变化把视图清空之后，要不要为**当前**这个身份补看一次数据？
 *
 * 清空是隐私要求（见 `DashboardView.clearIdentityBoundView`），但清完就没人再拉了：被动
 * 过期时 `reloadDashboard()` 早就跑完，它内部的代次检查和重试都不会再执行，页面会停在空
 * 状态直到用户手动刷新。所以"清空"和"为新身份重看"要分开判：
 * - 待登出窗口不补：服务端会话往往还活着，补看会带着旧 Cookie 把上一个账号的首页拉回来
 *   （那一刻只记下"欠一次刷新"，等墓碑清掉再补，见 `logoutSettled`）；
 * - 原因必须是身份真的换过：`""` 是模块刚加载、还没变过代次，初始化路径不该被它触发；
 *   `login` 由登录后的重新挂载自己拉数据（登录必然从 `/login` 跳回来，组件是新的）。
 * - `maxRefreshes` 是每次挂载的补看上限：被动过期每来一个 401 都会抬一次代次，不设上限
 *   就会让"补看 → 又一个 401 → 再补看"和后端互相打转。
 */
export function shouldRefreshForNewIdentity({
  epochReason: reason,
  logoutPending = false,
  refreshesDone = 0,
  maxRefreshes = 2,
} = {}) {
  if (logoutPending) return false;
  if (reason !== "expired" && reason !== "logout") return false;
  if (!Number.isFinite(maxRefreshes) || maxRefreshes <= 0) return false;
  return !(Number.isFinite(refreshesDone) && refreshesDone >= maxRefreshes);
}

// 墓碑被清掉的那一刻（服务端确认会话结束，或被一次新登录顶掉）。视图不能只 watch 代次：
// 主动登出是"先立墓碑 → 异步通知服务端 → 这一刻才允许为新身份补看数据"，补看时机落在
// 这里，而不是代次抬起的那一刻。
const logoutSettledTick = ref(0);

function completePendingLogout() {
  localStorage.removeItem(LOGOUT_PENDING_KEY);
  logoutSettledTick.value += 1;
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

/**
 * 换人判定用的"上一个账号是谁"。
 *
 * `love_uid` 在被动过期时会被 `clearAuthState` 删掉，而换人清理必须在那之后仍然知道
 * 前一个人是谁——共享电脑上的典型顺序是"A 的会话过期 → B 直接登录"，此时 love_uid
 * 已经是空的，只看它就等于承认不出换过人，A 的未同步写队列、快照、草稿全留在本机。
 * 所以另存一份只用于换人判定的标记，且**不**被登出流程删除：
 * - 不参与队列归属（那是 `love_outbox_uid`），不做草稿分 key（那是 `love_uid`），
 *   这两处一旦被它冒充就会把 A 的内容用 B 的会话提交出去；
 * - 同一个人重新登录时它与新 uid 相同 → 不清库，未同步内容照旧保住；
 * - 主动登出本来就会清库，留着它只会让下一次登录多做一次幂等清理。
 */
const LAST_UID_KEY = "love_last_uid";

export function rememberLastUid(uid) {
  if (!uid) return;
  try {
    localStorage.setItem(LAST_UID_KEY, uid);
  } catch (_) {
    /* 存储不可用：换人判定退回 love_uid，不影响登录本身。 */
  }
}

/** 登录成功时先抄下"上一个账号"，此时 love_uid 还没被摘掉或已被被动清场。 */
export function previousAccountUid() {
  try {
    return localStorage.getItem("love_uid") || localStorage.getItem(LAST_UID_KEY) || null;
  } catch (_) {
    return null;
  }
}

/**
 * 登录成功后确认"这次进来的是另一个人"（§6.2 / §7）：上一个账号留在本机的离线
 * 数据（未同步写队列、草稿、只读快照）到此必须清掉。
 *
 * 会话过期**不**清库——`clearAuthState` 只在主动登出时 wipeOffline，未同步的内容要
 * 留给同一个人重新登录。但"过期后换一个人直接登录"仍然是同一台电脑上的换人，隐私
 * 边界得成立。是不是同一个人只有 `/v1/auth/me` 回来的 uid 能证明，所以判定放在那里，
 * 前一个账号的标识取自 `previousAccountUid()`（含被动过期后仍然可读的备用标记）。
 */
/**
 * 抹掉本机所有按账号分 key 的聊天草稿（`love_cottage_chat_draft_v1:*`）。
 *
 * 这些草稿只活在 localStorage 里，服务端没有第二份，而 `wipeOfflineData()` 清的是
 * IndexedDB（drafts/outbox/snapshots/meta）——够不着它们。所以"这台电脑要交给下一个
 * 人"的两条路都必须显式清一次：主动登出与换账号登录。会话过期不走这里，那是同一个人
 * 只是暂时没身份，他重新登录后还要接着把那句话发出去。
 */
export function clearAccountScopedDrafts() {
  try {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith("love_cottage_chat_draft_v1:")) {
        localStorage.removeItem(key);
      }
    }
  } catch (_) {
    // 存储不可用时静默跳过。
  }
}

export function wipeAfterAccountSwitch(previousUid, newUid) {
  if (!previousUid || !newUid || previousUid === newUid) return false;
  // 判定成立 = 这台设备的前任换了，IndexedDB 与 localStorage 两侧都要收干净。
  clearAccountScopedDrafts();
  wipeOfflineData().catch(() => {});
  notifyServiceWorkerClearCache();
  return true;
}

export function useAuth() {
  async function initAuth() {
    if (initPromise) {
      return initPromise;
    }

    if (hasPendingLogout()) {
      // 上次登出没走完（关页/崩溃）：这次初始化接着把它做完，包括清库。
      clearAuthState({ disposeResources: true, wipeOffline: true });
      initPromise = retryPendingLogout().then(() => false).finally(() => {
        initPromise = null;
      });
      return initPromise;
    }

    const generation = authGeneration.value;
    initPromise = fetchMe()
      .then((user) => {
        if (generation !== authGeneration.value || hasPendingLogout()) {
          return false;
        }
        if (user?.uid) {
          localStorage.setItem("love_uid", user.uid);
          localStorage.setItem("love_outbox_uid", user.uid);
          rememberLastUid(user.uid);
        }
        setAuthToken("legacy", user.role);
        return true;
      })
      .catch((error) => {
        // The response interceptor clears a genuinely expired session. A
        // transient network/5xx failure must not silently log the user out.
        if (generation === authGeneration.value && error?.response?.status === 401) {
          // 会话过期（被动登出）：保留离线数据。用户离线期间排队的写入
          // 不该因为会话过期而丢失——重新登录后还能继续重放。
          clearAuthState({ wipeOffline: false });
        }
        // 非 401 的失败（离线、5xx）不能清 love_uid：它同时是聊天草稿的
        // 分 key，清掉会让该账号的草稿被当成匿名内容存取，恢复网络后也读不
        // 回来。换账号的清理由 LoginView.completeLogin 负责（登录成功即清），
        // 那条路径才有"确定换了人"的依据。
        return generation === authGeneration.value ? isAuth.value : false;
      })
      .finally(() => {
        initPromise = null;
      });

    return initPromise;
  }

  function setAuthToken(newToken, role, { newSession = false } = {}) {
    if (!newToken) {
      // 没有 token 同样属于被动状态，保留离线数据。
      clearAuthState({ wipeOffline: false });
      return;
    }
    if (newSession) {
      authGeneration.value += 1;
      authEpochReason.value = "login";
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

  /**
   * 清空本地鉴权状态。
   *
   * @param disposeResources 是否停掉与用户绑定的资源（一起听等）
   * @param wipeOffline 是否清空离线数据（草稿/写队列/快照），默认 false
   *
   * `wipeOffline` 必须只在**显式登出**时为 true。会话过期（401）走的也是
   * 这里，若一并清库，用户离线期间排队的写入会在被动登出时被删光——而这些
   * 正是他最想保住的内容。过期后队列保持原样，重新登录即可继续重放。
   * 默认取 false：漏传参数的调用方等同于被动清场，不该拿到删库的授权。
   */
  function clearAuthState({ disposeResources = true, wipeOffline = false } = {}) {
    authGeneration.value += 1;
    // `wipeOffline` 就是"用户自己按了退出"的代理判据（只有 `logout()` 与待登出重试用它）。
    authEpochReason.value = wipeOffline ? "logout" : "expired";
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
    // `love_last_uid` **故意不在这里删**：它是"上一个账号是谁"的唯一凭据，被动过期
    // 一删，过期后换人登录就再也认不出换过人（见 previousAccountUid 的说明）。
    // 按账号隔离的本地草稿只在**主动登出**时清除（下面的 `wipeOffline` 分支）。
    // 会话过期走的也是这个函数，那时把聊天草稿删掉等于替用户决定"这段没发出去的
    // 话不要了"——草稿和写队列一样，服务端没有第二份。共享电脑上的换人清理由
    // `wipeAfterAccountSwitch()` 负责，那条路才有"确定换了人"的依据。
    if (wipeOffline) {
      clearAccountScopedDrafts();
    }
    // 隐私边界与数据保全能给到的最大公约数（§6.2 / §7）：
    // - **主动登出**（`logout()` 传 wipeOffline: true）→ 清空本机离线数据（草稿/
    //   写队列/只读快照）与 SW 运行时缓存，共享电脑不留前任账号内容；
    // - **会话过期**（响应拦截器收到 401 落回这里）→ 只摘掉身份标记，数据原地保留。
    //   一次普通的 `GET /v1/articles` 撞上过期会话，绝不能顺手把用户离线写还没同步
    //   出去的正文和待重放队列删掉——那些内容服务端根本没有第二份。同账号重新登录
    //   后照常可用；真的换了人由 `wipeAfterAccountSwitch()` 在 `/me` 确认新 uid 后清。
    if (wipeOffline) {
      wipeOfflineData().catch(() => {});
      notifyServiceWorkerClearCache();
    }
  }

  async function logout() {
    // Stop user-bound resources immediately. The server request can still be
    // slow or fail while offline, but old audio and authenticated sockets must
    // never survive a local logout/account switch.
    localStorage.setItem(LOGOUT_PENDING_KEY, "true");
    // 只有这条路是"用户主动离开这台设备"，才有彻底清库的授权。
    clearAuthState({ disposeResources: true, wipeOffline: true });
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
    // 拦截器的全局 401 处理属于被动过期，必须保留离线数据。这里显式传
    // `wipeOffline: false` 而不是省下来靠默认值：默认值是"给漏传参数的调用方兜底"，
    // 一旦被改掉（例如哪天有人把删库当默认），被动过期就会跟着把待重放队列删光。
    // 这条语义由 src/stores/auth.test.js 的队列条数断言守住。
    setUnauthorizedHandler(() => clearAuthState({ wipeOffline: false }));
    unauthorizedHandlerBound = true;
  }

  /** 当前鉴权代次：异步操作可用它判断结果是否已过期（例如登出后才回来的响应）。 */
  const authEpoch = computed(() => authGeneration.value);
  /** 最近一次代次为何而变（`expired` / `logout` / `login`），决定要不要给用户提示。 */
  const epochReason = computed(() => authEpochReason.value);
  /** 待登出墓碑被清掉的计数：登出之后"什么时候可以重新拉数据"的信号（见 shouldRefreshForNewIdentity）。 */
  const logoutSettled = computed(() => logoutSettledTick.value);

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
    authEpoch,
    epochReason,
    logoutSettled,
    initAuth,
    prepareForLogin,
    setAuthToken,
    logout
  };
}
