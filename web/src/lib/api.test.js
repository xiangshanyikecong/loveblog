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

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import "fake-indexeddb/auto";
import { IDBFactory } from "fake-indexeddb";

import { api, fetchArticle, logoutApi, resolveAssetUrl, setUnauthorizedHandler, withSessionCacheMark } from "./api";
import { clearPublicAssetMarks, markPublicContent } from "./offline/snapshots";
import { offlineStore, resetOfflineDbForTests } from "./offline/db";
import { enqueueFailedRequest, listOutboxItems, matchQueueable, outboxState, setOutboxSender } from "./offline/outbox";

function rejectingAdapter(status) {
  return async (config) => Promise.reject({ config, response: { status } });
}

describe("API authentication classification", () => {
  it("bounds logout requests so an unreachable server cannot freeze navigation", async () => {
    const post = vi.spyOn(api, "post").mockResolvedValueOnce({ data: null });

    await logoutApi();

    expect(post).toHaveBeenCalledWith("/v1/auth/logout", undefined, {
      timeout: 5000,
      skipAuthInvalidation: true
    });
    post.mockRestore();
  });

  it("does not clear the session for a content-password challenge", async () => {
    const unauthorized = vi.fn();
    setUnauthorizedHandler(unauthorized);

    await expect(api.get("/v1/articles/protected", {
      skipAuthInvalidation: true,
      adapter: rejectingAdapter(401)
    })).rejects.toBeTruthy();

    expect(unauthorized).not.toHaveBeenCalled();
  });

  it("clears the session for an ordinary expired-session response", async () => {
    const unauthorized = vi.fn();
    setUnauthorizedHandler(unauthorized);

    await expect(api.get("/v1/cottage/listen/state", {
      adapter: rejectingAdapter(401)
    })).rejects.toBeTruthy();

    expect(unauthorized).toHaveBeenCalledOnce();
  });

  it("does not treat invalid login credentials as an expired session", async () => {
    const unauthorized = vi.fn();
    setUnauthorizedHandler(unauthorized);

    await expect(api.post("/v1/auth/login", {}, {
      adapter: rejectingAdapter(401)
    })).rejects.toBeTruthy();

    expect(unauthorized).not.toHaveBeenCalled();
  });
});

describe("asset URL allowlist", () => {
  it("rejects executable and non-media data schemes", () => {
    expect(resolveAssetUrl("javascript:alert(1)")).toBe("");
    expect(resolveAssetUrl("data:text/html,<script>alert(1)</script>")).toBe("");
    // SVG is a script-execution vector: the inline-asset allowlist is
    // bitmap-only by design.
    expect(resolveAssetUrl("data:image/svg+xml;base64,AA==")).toBe("");
  });

  it("allows expected remote and inline media schemes", () => {
    expect(resolveAssetUrl("https://cdn.example.test/photo.jpg"))
      .toBe("https://cdn.example.test/photo.jpg");
    expect(resolveAssetUrl("data:image/png;base64,AA=="))
      .toBe("data:image/png;base64,AA==");
    expect(resolveAssetUrl("data:image/jpeg;base64,AA=="))
      .toBe("data:image/jpeg;base64,AA==");
    expect(resolveAssetUrl("data:video/mp4;base64,AA=="))
      .toBe("data:video/mp4;base64,AA==");
  });
});

describe("public media cache marking", () => {
  it("does not mark uploads until the app has positively seen them public", () => {
    clearPublicAssetMarks();
    expect(resolveAssetUrl("/uploads/articles/plain.jpg")).toBe("/uploads/articles/plain.jpg");
  });

  it("marks the media of a public article returned by fetchArticle", async () => {
    clearPublicAssetMarks();
    const get = vi.spyOn(api, "get").mockResolvedValueOnce({
      data: {
        aid: "a1",
        visibility: "public",
        cover_url: "/uploads/articles/cover.jpg",
        blocks: [{ type: "image", content: "/uploads/articles/body.png" }],
      },
      headers: {},
    });

    await fetchArticle("a1");

    expect(resolveAssetUrl("/uploads/articles/cover.jpg")).toBe("/uploads/articles/cover.jpg?love_cache=public");
    expect(resolveAssetUrl("/uploads/articles/body.png")).toBe("/uploads/articles/body.png?love_cache=public");
    get.mockRestore();
  });

  it("never marks media fetched with a content password", async () => {
    clearPublicAssetMarks();
    const get = vi.spyOn(api, "get").mockResolvedValueOnce({
      data: {
        aid: "a2",
        visibility: "password_protected",
        cover_url: "/uploads/articles/secret.jpg",
        blocks: [],
      },
      headers: {},
    });

    await fetchArticle("a2", { password: "hunter2" });

    expect(resolveAssetUrl("/uploads/articles/secret.jpg")).toBe("/uploads/articles/secret.jpg");
    get.mockRestore();
  });

  it("keeps an existing query and fragment when adding the mark", () => {
    clearPublicAssetMarks();
    markPublicContent({ visibility: "public", cover_url: "/uploads/articles/marked.jpg" });
    expect(resolveAssetUrl("/uploads/articles/marked.jpg?v=2#top")).toBe(
      "/uploads/articles/marked.jpg?v=2&love_cache=public#top",
    );
  });

  it("does not mark the same asset twice", () => {
    clearPublicAssetMarks();
    markPublicContent({ visibility: "public", cover_url: "/uploads/articles/oncel.jpg" });
    expect(resolveAssetUrl("/uploads/articles/oncel.jpg?love_cache=public")).toBe(
      "/uploads/articles/oncel.jpg?love_cache=public",
    );
  });
});

describe("session-scoped offline reads", () => {
  // Service Worker 只在请求带上 love_uid 时才缓存/回退读缓存，避免把上一个
  // 账号的私有 JSON 交给后来的会话。标记只加在会被缓存的那批只读接口上。
  const previousStorage = Object.getOwnPropertyDescriptor(globalThis, "localStorage");

  function withUid(uid) {
    const data = new Map(uid === null ? [] : [["love_uid", String(uid)]]);
    Object.defineProperty(globalThis, "localStorage", {
      configurable: true,
      value: {
        getItem: (key) => (data.has(key) ? data.get(key) : null),
        setItem: (key, value) => data.set(key, String(value)),
        removeItem: (key) => data.delete(key),
      },
    });
  }

  function restoreStorage() {
    if (previousStorage) Object.defineProperty(globalThis, "localStorage", previousStorage);
    else delete globalThis.localStorage;
  }

  it("adds the account mark to whitelisted read-only GETs", () => {
    withUid("u1");
    try {
      expect(withSessionCacheMark({ method: "get", url: "/v1/articles" }).url).toBe("/v1/articles?love_uid=u1");
      expect(withSessionCacheMark({ method: "get", url: "/v1/articles?limit=10" }).url).toBe(
        "/v1/articles?limit=10&love_uid=u1",
      );
      expect(withSessionCacheMark({ method: "get", url: "/api/v1/dashboard" }).url).toBe(
        "/api/v1/dashboard?love_uid=u1",
      );
      // 重复调用（重放同一条配置）不会叠加第二个标记。
      expect(withSessionCacheMark({ method: "get", url: "/v1/articles?love_uid=u1" }).url).toBe(
        "/v1/articles?love_uid=u1",
      );
    } finally {
      restoreStorage();
    }
  });

  it("leaves uncached and unauthenticated requests untouched", () => {
    withUid("u1");
    try {
      // 不缓存的接口不必隔离，加了反而多一个查询参数。
      expect(withSessionCacheMark({ method: "get", url: "/v1/notifications" }).url).toBe("/v1/notifications");
      expect(withSessionCacheMark({ method: "post", url: "/v1/articles" }).url).toBe("/v1/articles");
      // 未登录（登出已清 love_uid）：SW 侧同样不会缓存这份响应。
      withUid(null);
      expect(withSessionCacheMark({ method: "get", url: "/v1/articles" }).url).toBe("/v1/articles");
    } finally {
      restoreStorage();
    }
  });
});

describe("offline write interceptor", () => {
  // 请求拦截器（api.js 注册在 axios 上）负责三件事：给可入队的创建类请求预置
  // Idempotency-Key（重放必须复用同一个键），**在发出那一刻**抄下归属账号，以及
  // 同资源还有未跑完的队列项时把这条在线直发改成入队（§6.2）。
  // 直接取 handlers[0].fulfilled 跑真实拦截逻辑，不去断言 axios 内部结构以外的东西。
  const intercept = (config) => api.interceptors.request.handlers[0].fulfilled(config);

  const previousStorage = Object.getOwnPropertyDescriptor(globalThis, "localStorage");

  function withUid(uid) {
    const data = new Map(uid === null ? [] : [["love_outbox_uid", String(uid)]]);
    Object.defineProperty(globalThis, "localStorage", {
      configurable: true,
      value: {
        getItem: (key) => (data.has(key) ? data.get(key) : null),
        setItem: (key, value) => data.set(key, String(value)),
        removeItem: (key) => data.delete(key),
      },
    });
  }

  function restoreStorage() {
    if (previousStorage) Object.defineProperty(globalThis, "localStorage", previousStorage);
    else delete globalThis.localStorage;
  }

  // 入队会顺手排一轮重放。测试只关心"这条请求有没有被改判成入队"，不需要真的发
  // 出去：暂停派发、发送器一律失败，队列项保持 pending，断言才稳定。
  beforeEach(async () => {
    outboxState.authPaused.value = true;
    setOutboxSender(() => Promise.reject(new Error("sender blocked in api test")));
    // 队列跨用例累积会污染"还剩几条"的断言：换一个全新的 IndexedDB 实例再建库。
    globalThis.indexedDB = new IDBFactory();
    await resetOfflineDbForTests();
  });

  afterEach(() => {
    outboxState.authPaused.value = false;
  });

  it("keeps a caller-provided Idempotency-Key so the replay reuses it", async () => {
    withUid("u1");
    try {
      const config = await intercept({
        method: "post",
        url: "/v1/articles",
        headers: { "Idempotency-Key": "caller-key-1" },
      });
      expect(config.headers["Idempotency-Key"]).toBe("caller-key-1");
      expect(config.__outboxKey).toBe("caller-key-1");
      expect(config.__outboxUid).toBe("u1");
    } finally {
      restoreStorage();
    }
  });

  it("mints a key for queueable creates that have none", async () => {
    withUid("u1");
    try {
      const config = await intercept({ method: "post", url: "/v1/checkins", headers: {} });
      expect(typeof config.headers["Idempotency-Key"]).toBe("string");
      expect(config.headers["Idempotency-Key"].length).toBeGreaterThan(8);
      expect(config.__outboxKey).toBe(config.headers["Idempotency-Key"]);
    } finally {
      restoreStorage();
    }
  });

  it("binds the queue owner to the account at send time", async () => {
    withUid("u1");
    try {
      const config = await intercept({ method: "post", url: "/v1/timeline", headers: {} });
      expect(config.__outboxUid).toBe("u1");
    } finally {
      restoreStorage();
    }
  });

  it("leaves non-queueable writes without outbox bookkeeping", async () => {
    withUid("u1");
    try {
      const config = await intercept({ method: "post", url: "/v1/albums/cover", headers: {} });
      expect(config.__outboxKey).toBeUndefined();
      expect(config.__outboxUid).toBeUndefined();
    } finally {
      restoreStorage();
    }
  });

  it("diverts an online send into the queue when the same resource is still busy", async () => {
    withUid("u1");
    try {
      const queued = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "还没同步出去的旧改动" }),
        headers: { "If-Match": "3" },
        __outboxUid: "u1",
        // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
        __outboxProtected: false,
      });
      expect(queued).not.toBeNull();

      // 同资源的删除在线也发得出去，但顺序会反过来：删除先到服务端，队列里那条
      // 旧更新随后重放就撞上"文章已删除"。拦截器必须把它也排进队列。
      await expect(
        intercept({ method: "delete", url: "/v1/articles/7", headers: {} })
      ).rejects.toMatchObject({ name: "OutboxQueuedError" });

      const items = await listOutboxItems();
      expect(items.map((item) => item.method)).toEqual(["PUT", "DELETE"]);
      expect(items.every((item) => item.resourceKey === "article:7")).toBe(true);
    } finally {
      restoreStorage();
    }
  });

  it("still sends writes on an unrelated resource while one is queued", async () => {
    withUid("u1");
    try {
      await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "旧改动" }),
        headers: { "If-Match": "3" },
        __outboxUid: "u1",
        // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
        __outboxProtected: false,
      });
      const config = await intercept({ method: "delete", url: "/v1/articles/8", headers: {} });
      expect(config.__outboxUid).toBe("u1");
      expect(await listOutboxItems()).toHaveLength(1);
    } finally {
      restoreStorage();
    }
  });

  it("holds a later online write behind an unresolved dead-letter on the same resource", async () => {
    withUid("u1");
    try {
      const queued = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "旧改动" }),
        headers: { "If-Match": "3" },
        __outboxUid: "u1",
        // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
        __outboxProtected: false,
      });
      // 死信代表"那一次写没落到服务端"。让新的删除先走，顺序就散了：文章删掉之后
      // 那次失败的更新再重放只会撞上 404，而用户以为两条都同步过（§6.2/§6.5）。
      // 冻结只到该资源，用户在面板里重试或丢弃即解除。
      const s = await offlineStore("outbox");
      await s.put({ ...queued, status: "dead" });
      const config = await intercept({ method: "delete", url: "/v1/articles/7", headers: {} }).catch(
        (error) => error
      );
      expect(config?.name).toBe("OutboxQueuedError");
      const items = await listOutboxItems();
      expect(items).toHaveLength(2);
      expect(items[1].kind).toBe("article.delete");
      // 别的资源不受影响。
      const other = await intercept({ method: "delete", url: "/v1/articles/8", headers: {} });
      expect(other.__outboxUid).toBe("u1");
    } finally {
      restoreStorage();
    }
  });

  it("lets the replay itself bypass the same-resource gate", async () => {
    withUid("u1");
    try {
      await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "旧改动" }),
        headers: { "If-Match": "3" },
        __outboxUid: "u1",
        // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
        __outboxProtected: false,
      });
      // 重放带着 __outboxSkip：它本身就是队首，不能再排到自己后面（那等于无限入队）。
      const config = await intercept({
        method: "put",
        url: "/v1/articles/7",
        headers: { "If-Match": "3" },
        __outboxSkip: true,
      });
      expect(config.__outboxSkip).toBe(true);
      expect(await listOutboxItems()).toHaveLength(1);
    } finally {
      restoreStorage();
    }
  });

  it("sends the request when the queue refuses to take it", async () => {
    withUid("u1");
    try {
      // 受密码保护的载荷规定不落队列（明文密码不能躺在本机）。此时若拦截器只
      // 吞请求不入队，用户会看到"已排队"却什么都没发生——必须照常发出去。
      const blocked = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "旧改动" }),
        headers: { "If-Match": "3" },
        __outboxUid: "u1",
        // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
        __outboxProtected: false,
      });
      expect(blocked).not.toBeNull();
      const config = await intercept({
        method: "put",
        url: "/v1/articles/7",
        data: JSON.stringify({ title: "改成密码保护", password: "hunter2" }),
        headers: {},
      });
      expect(config.__outboxUid).toBe("u1");
      expect(await listOutboxItems()).toHaveLength(1);
    } finally {
      restoreStorage();
    }
  });
});
