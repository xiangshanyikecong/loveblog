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

import "fake-indexeddb/auto";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { IDBFactory } from "fake-indexeddb";

import { offlineStore, resetOfflineDbForTests } from "../lib/offline/db";

const mocks = vi.hoisted(() => ({
  fetchMe: vi.fn(),
  logoutApi: vi.fn(),
  setUnauthorizedHandler: vi.fn(),
  disposeListenPlayer: vi.fn()
}));

vi.mock("../lib/api", () => ({
  fetchMe: mocks.fetchMe,
  logoutApi: mocks.logoutApi,
  setUnauthorizedHandler: mocks.setUnauthorizedHandler
}));

vi.mock("./listenPlayer", () => ({
  disposeListenPlayer: mocks.disposeListenPlayer
}));

function memoryStorage(initial = {}) {
  const values = new Map(Object.entries(initial));
  const RESERVED = new Set(["getItem", "setItem", "removeItem"]);
  const storage = {
    getItem: vi.fn((key) => values.get(key) ?? null),
    setItem: vi.fn((key, value) => {
      values.set(key, String(value));
      sync();
    }),
    removeItem: vi.fn((key) => {
      values.delete(key);
      sync();
    })
  };
  // 真实 localStorage 的条目本身可枚举（`clearAuthState` 用 `Object.keys(localStorage)`
  // 扫账号草稿），所以把 Map 里的键同步到对象上，否则这个假实现扫不到任何东西。
  function sync() {
    for (const key of Object.keys(storage)) {
      if (!RESERVED.has(key)) delete storage[key];
    }
    for (const [key, value] of values) storage[key] = value;
  }
  sync();
  return storage;
}

function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

async function loadAuth(initialStorage = {}) {
  vi.resetModules();
  vi.stubGlobal("localStorage", memoryStorage(initialStorage));
  vi.stubGlobal("window", { addEventListener: vi.fn() });
  return import("./auth.js");
}

beforeEach(() => {
  mocks.fetchMe.mockReset();
  mocks.logoutApi.mockReset();
  mocks.setUnauthorizedHandler.mockReset();
  mocks.disposeListenPlayer.mockReset();
});

describe("auth logout lifecycle", () => {
  it("keeps a tombstone after an offline logout so init cannot restore the cookie session", async () => {
    mocks.logoutApi.mockRejectedValueOnce(new Error("offline"));
    const { useAuth } = await loadAuth({ love_is_auth: "true", love_role: "PartnerA" });
    const auth = useAuth();

    await expect(auth.logout()).resolves.toBe(false);
    expect(localStorage.getItem("love_logout_pending")).toBe("true");

    mocks.fetchMe.mockResolvedValue({ role: "PartnerA" });
    mocks.logoutApi.mockRejectedValueOnce(new Error("still offline"));
    await expect(auth.initAuth()).resolves.toBe(false);
    expect(mocks.fetchMe).not.toHaveBeenCalled();
    expect(auth.token.value).toBe("");
  });

  it("clears the tombstone after a later server logout succeeds", async () => {
    mocks.logoutApi.mockResolvedValueOnce(undefined);
    const { useAuth } = await loadAuth({ love_logout_pending: "true" });
    const auth = useAuth();

    await expect(auth.initAuth()).resolves.toBe(false);
    expect(localStorage.getItem("love_logout_pending")).toBeNull();
    expect(mocks.fetchMe).not.toHaveBeenCalled();
  });

  it("allows an explicit new login to replace a pending logout", async () => {
    const { useAuth } = await loadAuth({ love_logout_pending: "true" });
    const auth = useAuth();

    auth.setAuthToken("legacy", "PartnerB", { newSession: true });
    expect(localStorage.getItem("love_logout_pending")).toBeNull();
    expect(auth.token.value).toBe("legacy");
  });

  it("does not restore auth when an older me request resolves after logout", async () => {
    const me = deferred();
    mocks.fetchMe.mockReturnValueOnce(me.promise);
    mocks.logoutApi.mockResolvedValueOnce(undefined);
    const { useAuth } = await loadAuth({ love_is_auth: "true", love_role: "PartnerA" });
    const auth = useAuth();

    const initializing = auth.initAuth();
    await auth.logout();
    me.resolve({ role: "PartnerA" });

    await expect(initializing).resolves.toBe(false);
    expect(auth.token.value).toBe("");
  });

  it("waits for an in-flight logout before allowing a new login request", async () => {
    const serverLogout = deferred();
    mocks.logoutApi.mockReturnValueOnce(serverLogout.promise);
    const { useAuth } = await loadAuth({ love_is_auth: "true", love_role: "PartnerA" });
    const auth = useAuth();

    const loggingOut = auth.logout();
    let prepared = false;
    const preparing = auth.prepareForLogin().then(() => { prepared = true; });
    await Promise.resolve();
    expect(prepared).toBe(false);

    serverLogout.resolve();
    await Promise.all([loggingOut, preparing]);
    expect(prepared).toBe(true);
  });

  it("does not allow a new login while the previous server logout is unconfirmed", async () => {
    mocks.logoutApi.mockRejectedValueOnce(new Error("timeout"));
    const { useAuth } = await loadAuth({ love_logout_pending: "true" });
    const auth = useAuth();

    await expect(auth.prepareForLogin()).resolves.toBe(false);
    expect(localStorage.getItem("love_logout_pending")).toBe("true");
  });
});

describe("auth epoch and passive invalidation", () => {
  /** 取出拦截器注册的全局 401 处理（被动过期走的就是这条，wipeOffline: false）。 */
  function unauthorizedHandler() {
    const call = mocks.setUnauthorizedHandler.mock.calls.at(-1);
    return call?.[0];
  }

  it("bumps the epoch when the session dies while a request is in flight", async () => {
    // 请求发出后收到 401，晚到的旧响应必须被调用方丢弃（DashboardView 一类按
    // `authEpoch` 比对后再落数据）。代次若是普通 `let`，`authEpoch` 这个 computed
    // 没有响应式依赖，会永远返回首次读到的值，检查形同不存在——旧账号的内容被应用，
    // 还会写进刚刚空出来的匿名快照作用域。
    const { useAuth } = await loadAuth({ love_is_auth: "true", love_role: "PartnerA", love_uid: "uid-a" });
    const auth = useAuth();
    const before = auth.authEpoch.value;

    unauthorizedHandler()();

    expect(auth.authEpoch.value).not.toBe(before);
    expect(auth.token.value).toBe("");
    expect(localStorage.getItem("love_uid")).toBeNull();
  });

  it("leaves the epoch alone for a normal response", async () => {
    // 正常路径不能被误伤：没有失效事件时代次保持稳定，请求方的"结果是否过期"判据
    // 才会通过，页面照常渲染。
    const { useAuth } = await loadAuth({ love_is_auth: "true", love_role: "PartnerA" });
    const auth = useAuth();
    const before = auth.authEpoch.value;

    auth.setAuthToken("legacy", "PartnerA");

    expect(auth.authEpoch.value).toBe(before);
    expect(auth.token.value).toBe("legacy");
  });

  it("keeps a readable previous-account marker after a passive expiry", async () => {
    // 过期后换人登录也要能认出"换了人"——`wipeAfterAccountSwitch` 的判据就是它，
    // 而被动过期会把 love_uid 摘掉。备份标记必须活过清场，并且指向刚失效的那个账号。
    mocks.fetchMe.mockResolvedValue({ uid: "uid-a", role: "PartnerA" });
    const { useAuth, previousAccountUid } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
    });
    const auth = useAuth();

    await expect(auth.initAuth()).resolves.toBe(true);
    expect(localStorage.getItem("love_last_uid")).toBe("uid-a");

    unauthorizedHandler()();

    expect(localStorage.getItem("love_uid")).toBeNull();
    expect(previousAccountUid()).toBe("uid-a");
  });

  it("clears the previous account's chat drafts when a different account logs in", async () => {
    // 共享电脑上的典型顺序：A 的会话过期（只摘身份，内容原地留着）→ B 直接登录。
    // 这时 love_uid 已经空了，换人判定只剩 love_last_uid 可依据；判定一旦成立，
    // A 的草稿也必须一起抹掉——那些 key 在 localStorage 里，清 IndexedDB 的
    // `wipeOfflineData()` 够不着它们。
    const { useAuth, previousAccountUid, wipeAfterAccountSwitch } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
      love_uid: "uid-a",
      love_last_uid: "uid-a",
      "love_cottage_chat_draft_v1:uid-a": JSON.stringify({ draft: "A 没发出去的话", futureAtInput: "" }),
    });
    // 全局 401 处理是在 useAuth() 里绑定的，先把它挂上。
    useAuth();

    unauthorizedHandler()();
    expect(previousAccountUid()).toBe("uid-a");
    expect(wipeAfterAccountSwitch(previousAccountUid(), "uid-b")).toBe(true);
    expect(localStorage.getItem("love_cottage_chat_draft_v1:uid-a")).toBeNull();

    // 同一个人重新登录：判定不成立，草稿原样保住。
    localStorage.setItem("love_cottage_chat_draft_v1:uid-b", JSON.stringify({ draft: "B 的话" }));
    expect(wipeAfterAccountSwitch("uid-b", "uid-b")).toBe(false);
    expect(localStorage.getItem("love_cottage_chat_draft_v1:uid-b")).toContain("B 的话");
  });

  it("keeps account-scoped chat drafts on passive expiry and drops them on explicit logout", async () => {
    // 会话过期只是"暂时没身份"，同一个人重新登录后还要接着用；聊天草稿和写队列
    // 一样，服务端没有第二份。只有主动登出（这台电脑可能交给下一个人）才清。
    const { useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
      love_uid: "uid-a",
      "love_cottage_chat_draft_v1:uid-a": JSON.stringify({ draft: "没发出去的话", futureAtInput: "" }),
    });
    const auth = useAuth();

    unauthorizedHandler()();
    expect(localStorage.getItem("love_cottage_chat_draft_v1:uid-a")).toContain("没发出去的话");

    mocks.logoutApi.mockResolvedValueOnce(undefined);
    await auth.logout();
    expect(localStorage.getItem("love_cottage_chat_draft_v1:uid-a")).toBeNull();
  });

  it("labels why the epoch last changed so a 401 toast survives the right cases", async () => {
    // 三种"代次变了"在调用方看起来一模一样：被动过期、主动登出、换账号登录。而该不该
    // 弹"会话已过期"恰恰取决于此——刚按了退出的人不需要被提醒他退出了，重新登录成功的人
    // 更不该看到过期提示。代次和原因必须成对更新：调用方是 watch(authEpoch) 之后再读
    // epochReason 的，任何一处漏改都会让它读到**上一次**变化的原因。
    const { useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
      love_uid: "uid-a",
    });
    const auth = useAuth();
    expect(auth.epochReason.value).toBe("");

    unauthorizedHandler()();
    expect(auth.epochReason.value).toBe("expired");

    // 过期之后换账号登录：原因必须跟着换成 login，否则登录页/仪表盘会把新会话当过期处理。
    const afterExpiry = auth.authEpoch.value;
    auth.setAuthToken("legacy", "PartnerB", { newSession: true });
    expect(auth.authEpoch.value).not.toBe(afterExpiry);
    expect(auth.epochReason.value).toBe("login");

    // 再主动登出：这次是 logout，不是 expired。
    mocks.logoutApi.mockResolvedValueOnce(undefined);
    await auth.logout();
    expect(auth.epochReason.value).toBe("logout");

    // 空 token 的 setAuthToken 走的是默认 wipeOffline: false 那条被动清场路径；断言它算
    // expired，等于把"漏传参数＝不给删库授权"这个默认值钉住。
    auth.setAuthToken("");
    expect(auth.epochReason.value).toBe("expired");
  });
});

describe("pending-logout visibility", () => {
  it("reads the tombstone live, including one written after the module loaded", async () => {
    // 调用方（DashboardView 那条"只为当前身份重试一次"）是在登出**之后**才问这件事的。
    // auth.js 里的 logoutWasPending 是模块加载时的一次性快照，若 isLogoutPending 抄了它，
    // 登出期间这个函数会一直返回 false，重试就带着旧 Cookie 发出去，把上一个账号的仪表盘
    // 数据读回已经清空的视图里。
    const { isLogoutPending } = await loadAuth({});
    expect(isLogoutPending()).toBe(false);

    localStorage.setItem("love_logout_pending", "true");
    expect(isLogoutPending()).toBe(true);

    localStorage.removeItem("love_logout_pending");
    expect(isLogoutPending()).toBe(false);
  });

  it("sees the tombstone the real logout raises, and loses it once the server confirms", async () => {
    // 光测读写还不够：真正要保证的是"登出到服务端确认之间"这段窗口能被认出来。
    // 服务端失败时墓碑留着（会话可能还活着，重试依然是泄漏路径），确认成功后才消失。
    const { useAuth, isLogoutPending } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
    });
    const auth = useAuth();
    expect(isLogoutPending()).toBe(false);

    mocks.logoutApi.mockRejectedValueOnce(new Error("offline"));
    await expect(auth.logout()).resolves.toBe(false);
    expect(isLogoutPending()).toBe(true);

    mocks.logoutApi.mockResolvedValueOnce(undefined);
    await expect(auth.prepareForLogin()).resolves.toBe(true);
    expect(isLogoutPending()).toBe(false);
  });

  it("answers false instead of throwing when storage is unreadable", async () => {
    // 无痕模式/被站点屏蔽存储时 getItem 会直接抛。isLogoutPending 在渲染与重试的判断路径上
    // 被同步调用，异常冒出去就是整页白屏，所以它必须把故障折成"没有待登出"。
    const { isLogoutPending } = await loadAuth({});
    localStorage.getItem = () => {
      throw new Error("SecurityError: storage is blocked");
    };
    expect(isLogoutPending()).toBe(false);
  });
});

describe("expired-session notice rule", () => {
  /** 拦截器注册的全局 401 处理（被动过期的真实入口，wipeOffline: false）。 */
  const unauthorizedHandler = () => mocks.setUnauthorizedHandler.mock.calls.at(-1)?.[0];

  it("only fires for a 401 that really ended the session", async () => {
    const { shouldNotifyExpiredSession } = await loadAuth({});
    const withExpired = (over = {}) =>
      shouldNotifyExpiredSession({ status: 401, epochReason: "expired", ...over });

    expect(withExpired()).toBe(true);
    // 待登出窗口里回来的 401 不算过期：服务端会话可能还活着，那句提示会指错原因。
    expect(withExpired({ logoutPending: true })).toBe(false);
    expect(shouldNotifyExpiredSession({ status: 503, epochReason: "expired" })).toBe(false);
    expect(shouldNotifyExpiredSession({ status: 401, epochReason: "logout" })).toBe(false);
    expect(shouldNotifyExpiredSession({ status: 401, epochReason: "login" })).toBe(false);
    // 调用方漏传参数（包括整个对象没传）时一律保持静默，不要凭空弹一句"会话已过期"。
    expect(shouldNotifyExpiredSession()).toBe(false);
    expect(shouldNotifyExpiredSession({ status: 401 })).toBe(false);
  });

  it("reads the reason straight off the store so view and tests cannot drift", async () => {
    // 视图里喂进去的是 `auth.epochReason.value` 与 `isLogoutPending()` 的实际取值，
    // 不是手写的字符串常量。两者一旦对不上（例如有人把 logout 的原因写成 "logged_out"），
    // 上面那张真值表就只是在测一个没人在用的函数。
    mocks.logoutApi.mockResolvedValue(undefined);
    const { useAuth, isLogoutPending, shouldNotifyExpiredSession } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
      love_uid: "uid-a",
    });
    const auth = useAuth();
    const ask = () =>
      shouldNotifyExpiredSession({
        status: 401,
        epochReason: auth.epochReason.value,
        logoutPending: isLogoutPending(),
      });

    unauthorizedHandler()();
    expect(ask()).toBe(true);

    auth.setAuthToken("legacy", "PartnerA", { newSession: true });
    expect(ask()).toBe(false);

    await auth.logout();
    expect(ask()).toBe(false);
  });
});

describe("identity-change refresh policy", () => {
  /** 拦截器注册的全局 401 处理（被动过期的真实入口，wipeOffline: false）。 */
  const unauthorizedHandler = () => mocks.setUnauthorizedHandler.mock.calls.at(-1)?.[0];

  it("refuses a refetch that is not owed to an identity change", async () => {
    const { shouldRefreshForNewIdentity } = await loadAuth({});
    // 待登出窗口里补看会带着旧 Cookie 把上一个账号的首页读回已经清空的视图。
    expect(shouldRefreshForNewIdentity({ epochReason: "expired", logoutPending: true })).toBe(false);
    expect(shouldRefreshForNewIdentity({ epochReason: "logout", logoutPending: true })).toBe(false);
    // 没变过身份（初始化）与刚建立会话（登录后本来是一次全新挂载）都不该由这条路补看。
    expect(shouldRefreshForNewIdentity({ epochReason: "" })).toBe(false);
    expect(shouldRefreshForNewIdentity({ epochReason: "login" })).toBe(false);
    expect(shouldRefreshForNewIdentity()).toBe(false);
  });

  it("bounds the refetch so a 401 cannot loop with it", async () => {
    const { shouldRefreshForNewIdentity } = await loadAuth({});
    const expired = { epochReason: "expired" };
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 0 })).toBe(true);
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 1 })).toBe(true);
    // 默认额度 2：被动过期每来一个 401 都会抬代次，不封顶就会和后端互相触发。
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 2 })).toBe(false);
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 9 })).toBe(false);
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 0, maxRefreshes: 1 })).toBe(true);
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: 1, maxRefreshes: 1 })).toBe(false);
    // 额度本身不可用（0、负数、NaN）时一律不补看，不能因为比较失败就变成无限次。
    expect(shouldRefreshForNewIdentity({ ...expired, maxRefreshes: 0 })).toBe(false);
    expect(shouldRefreshForNewIdentity({ ...expired, maxRefreshes: -1 })).toBe(false);
    expect(shouldRefreshForNewIdentity({ ...expired, maxRefreshes: NaN })).toBe(false);
    // 已补看次数缺失/不是数字按"还没补过"处理，而不是永久放行。
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: undefined })).toBe(true);
    expect(shouldRefreshForNewIdentity({ ...expired, refreshesDone: NaN })).toBe(true);
  });

  it("refetches for the ordering the report describes: dashboard first, memories 401 later", async () => {
    // 视图喂进判据的是 store 的真实取值，不是手写的字符串常量：两边一旦漂开（例如有人把
    // 原因写成 "logged_out"），真值表就只是在测一个没人在用的函数。
    mocks.logoutApi.mockResolvedValue(undefined);
    const { isLogoutPending, shouldRefreshForNewIdentity, useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
    });
    const auth = useAuth();
    const owed = () =>
      shouldRefreshForNewIdentity({
        epochReason: auth.epochReason.value,
        logoutPending: isLogoutPending(),
      });

    // 挂载时那批请求还在路上：身份没变过，这个监听器不该抢着补看。
    expect(owed()).toBe(false);

    // memories 随后回 401 → 被动过期：代次抬起、没有墓碑，公开首页必须被重新拉回来。
    unauthorizedHandler()();
    expect(auth.epochReason.value).toBe("expired");
    expect(owed()).toBe(true);
  });

  it("stops refetching once the budget is spent during a run of 401s", async () => {
    // 被动过期没有"只报一次"：首页、memories、下一次心跳…每个还没落地的请求都会把代次
    // 再抬一次。补看若跟着每次都发出去，就变成"补看 → 又一个 401 → 再补看"的死循环，
    // 共享电脑上还会持续给一个已经不属于他的会话发请求。
    mocks.logoutApi.mockResolvedValue(undefined);
    const { isLogoutPending, shouldRefreshForNewIdentity, useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
    });
    const auth = useAuth();
    let refreshesDone = 0;
    const decisions = [];

    for (let round = 0; round < 4; round += 1) {
      unauthorizedHandler()();
      const allowed = shouldRefreshForNewIdentity({
        epochReason: auth.epochReason.value,
        logoutPending: isLogoutPending(),
        refreshesDone,
        maxRefreshes: 2,
      });
      decisions.push(allowed);
      if (allowed) refreshesDone += 1;
    }

    expect(decisions).toEqual([true, true, false, false]);
    expect(refreshesDone).toBe(2);
  });

  it("unlocks the refetch at the moment a confirmed logout settles", async () => {
    // 主动登出停在首页上时，代次抬起的那一刻还不能补看（服务端会话往往仍活着）；
    // 服务端确认之后才解锁。视图 watch 的就是 `logoutSettled`，它必须真的在那一刻变化。
    const { isLogoutPending, shouldRefreshForNewIdentity, useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
    });
    const auth = useAuth();

    mocks.logoutApi.mockRejectedValueOnce(new Error("offline"));
    await expect(auth.logout()).resolves.toBe(false);
    expect(auth.epochReason.value).toBe("logout");
    expect(auth.logoutSettled.value).toBe(0);
    expect(
      shouldRefreshForNewIdentity({ epochReason: auth.epochReason.value, logoutPending: isLogoutPending() })
    ).toBe(false);

    mocks.logoutApi.mockResolvedValueOnce(undefined);
    await expect(auth.prepareForLogin()).resolves.toBe(true);
    expect(auth.logoutSettled.value).toBe(1);
    expect(
      shouldRefreshForNewIdentity({ epochReason: auth.epochReason.value, logoutPending: isLogoutPending() })
    ).toBe(true);
  });
});

describe("global 401 handler against the unsynced write queue", () => {
  /** 队列条数：直接读 IndexedDB 的 outbox 仓库，而不是在源码里找关键字。 */
  async function queuedWrites() {
    const store = await offlineStore("outbox");
    if (!store) return -1;
    return (await store.getAll()).length;
  }

  async function waitUntil(predicate, timeoutMs = 1500) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (await predicate()) return true;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    return false;
  }

  it("keeps queued writes when the registered 401 handler fires and clears them on logout", async () => {
    // 这条用例专门补"只断言源码字符串"挡不住的回归：`wipeOfflineData()` 一旦被挪出
    // `if (wipeOffline)`，字符串断言照样通过，而用户离线期间排队的正文会在一次普通
    // 401 后被删光。这里走拦截器注册的那个处理函数（被动过期的真实入口），查的是
    // 队列在库里的实际条数；再用主动登出作对照，确认那条路确实清库。
    globalThis.indexedDB = new IDBFactory();
    await resetOfflineDbForTests();

    const { useAuth } = await loadAuth({
      love_is_auth: "true",
      love_role: "PartnerA",
      love_uid: "uid-a",
      love_outbox_uid: "uid-a",
    });
    const auth = useAuth();

    const store = await offlineStore("outbox");
    await store.add({
      kind: "article.create",
      method: "POST",
      url: "/v1/articles",
      body: JSON.stringify({ title: "离线写的文章", blocks: [] }),
      contentType: "application/json",
      ifMatch: null,
      idempotencyKey: "k-survive-401",
      resourceKey: "article:new",
      ownerUid: "uid-a",
      createdAt: Date.now(),
      attempts: 0,
      nextAttemptAt: 0,
      lastError: null,
      status: "pending",
    });
    expect(await queuedWrites()).toBe(1);

    const handler = mocks.setUnauthorizedHandler.mock.calls.at(-1)?.[0];
    expect(typeof handler).toBe("function");
    handler();

    // 身份标记被摘掉（会话确实失效了），但待重放的内容一条都不能少。
    expect(localStorage.getItem("love_uid")).toBeNull();
    expect(localStorage.getItem("love_outbox_uid")).toBeNull();
    expect(auth.token.value).toBe("");
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(await queuedWrites()).toBe(1);

    mocks.logoutApi.mockResolvedValueOnce(undefined);
    await auth.logout();
    expect(await waitUntil(async () => (await queuedWrites()) === 0)).toBe(true);
  });
});
