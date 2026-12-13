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
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { IDBFactory } from "fake-indexeddb";

import { offlineStore, resetOfflineDbForTests } from "./db";
import { bindDraftToServerAid, resolveDraftServerAid } from "./drafts";
import {
  enqueueFailedRequest,
  flushOutbox,
  listOutboxItems,
  matchQueueable,
  outboxState,
  overwriteConflict,
  retryDeadItem,
  setOutboxSender,
} from "./outbox";

function networkError(message = "network down") {
  const error = new Error(message);
  error.name = "TypeError"; // axios 网络失败的实际形态：无 response
  return error;
}

function httpError(status, data = {}) {
  const error = new Error(`HTTP ${status}`);
  error.response = { status, data, config: {} };
  return error;
}

/** 一次「离线新建文章」的请求配置：__outboxLocalId 是编辑器的本地创作句柄。 */
function articleCreateConfig(key, title) {
  return {
    method: "post",
    url: "/v1/articles",
    data: JSON.stringify({ title, blocks: [] }),
    headers: { "Content-Type": "application/json", "Idempotency-Key": key },
    __outboxKey: key,
    __outboxLocalId: "new",
    __outboxUid: globalThis.localStorage?.getItem("love_outbox_uid") || null,
    // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
    __outboxProtected: false,
  };
}

/** 直接写一条队列记录，用来构造正常入队路径产不出的形态（如无归属旧数据）。 */
async function seedOutboxItem(overrides = {}) {
  const s = await offlineStore("outbox");
  return s.add({
    kind: "moment.create",
    method: "POST",
    url: "/v1/timeline",
    body: JSON.stringify({ content: "升级前遗留的无归属写入" }),
    contentType: "application/json",
    ifMatch: null,
    idempotencyKey: "legacy-key",
    createdAt: Date.now(),
    attempts: 0,
    nextAttemptAt: 0,
    lastError: null,
    status: "pending",
    ...overrides,
  });
}

beforeEach(async () => {
  globalThis.indexedDB = new IDBFactory();
  await resetOfflineDbForTests();
  outboxState.authPaused.value = false;
  setOutboxSender(() => Promise.reject(new Error("sender not configured in test")));
  // node 环境没有 localStorage；outbox 用 love_outbox_uid 判定队列归属。
  globalThis.localStorage = {
    _data: new Map(),
    getItem(k) {
      return this._data.has(k) ? this._data.get(k) : null;
    },
    setItem(k, v) {
      this._data.set(k, String(v));
    },
    removeItem(k) {
      this._data.delete(k);
    },
  };
  // 入队要求归属账号已确定（无 uid 的写入不入队），给默认已登录账号。
  // love_uid 同时是草稿键与「本地句柄 → 服务端 id」映射的账号段（stores/auth.js
  // 在 /me 成功后一起写这两个键），需要验证跨账号行为的用例自行覆盖这些值。
  globalThis.localStorage.setItem("love_outbox_uid", "uid-default");
  globalThis.localStorage.setItem("love_uid", "uid-default");
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("matchQueueable", () => {
  it("matches whitelisted write operations", () => {
    expect(matchQueueable("post", "/v1/articles")?.kind).toBe("article.create");
    expect(matchQueueable("PUT", "/v1/articles/42")?.kind).toBe("article.update");
    expect(matchQueueable("delete", "/v1/timeline/m1")?.kind).toBe("moment.delete");
    expect(matchQueueable("post", "/v1/timeline/m1/comments")?.kind).toBe("moment.comment");
    expect(matchQueueable("post", "/v1/checkins")?.kind).toBe("checkin.create");
  });

  it("rejects non-whitelisted operations", () => {
    expect(matchQueueable("post", "/v1/listen/session")).toBeNull();
    expect(matchQueueable("post", "/v1/uploads/timeline")).toBeNull();
    expect(matchQueueable("get", "/v1/articles")).toBeNull();
    expect(matchQueueable("put", "/v1/albums/1")).toBeNull();
    expect(matchQueueable("post", "/v1/articles/1/comments")).toBeNull();
  });
});

describe("outbox replay engine", () => {
  it("replays a queued creation and removes the item on success", async () => {
    const send = vi.fn().mockResolvedValue({ data: { aid: "a1" } });
    setOutboxSender(send);

    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/articles",
      data: JSON.stringify({ title: "hi" }),
      headers: { "Content-Type": "application/json", "Idempotency-Key": "k1" },
      __outboxKey: "k1",
      // 创建类必须带本次创作的本地句柄，否则资源键推不出来（§4.2）。
      __outboxLocalId: "new",
    });
    expect(item).not.toBeNull();
    expect(outboxState.pendingCount.value).toBe(1);

    await flushOutbox();

    expect(send).toHaveBeenCalledTimes(1);
    const config = send.mock.calls[0][0];
    expect(config.method).toBe("POST");
    expect(config.url).toBe("/v1/articles");
    expect(config.headers["Idempotency-Key"]).toBe("k1");
    expect(await listOutboxItems()).toHaveLength(0);
    expect(outboxState.pendingCount.value).toBe(0);
  });

  it("treats 404 on queued deletes as success", async () => {
    setOutboxSender(vi.fn().mockRejectedValue(httpError(404, { detail: "gone" })));

    await enqueueFailedRequest(matchQueueable("delete", "/v1/timeline/m9"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "delete",
      url: "/v1/timeline/m9",
      data: null,
      headers: {},
    });
    await flushOutbox();

    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("dead-letters non-retryable 4xx validation failures", async () => {
    setOutboxSender(vi.fn().mockRejectedValue(httpError(422, { detail: "bad" })));

    await enqueueFailedRequest(matchQueueable("post", "/v1/checkins"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/checkins",
      data: JSON.stringify({ mood: "x" }),
      headers: {},
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("dead");
    expect(items[0].lastError).toBe("HTTP 422");
  });

  it("pauses the whole queue on 401 and keeps the item", async () => {
    setOutboxSender(vi.fn().mockRejectedValue(httpError(401)));

    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "hi" }),
      headers: {},
    });
    await flushOutbox();

    expect(outboxState.authPaused.value).toBe(true);
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
  });

  it("flags replayed requests with skipAuthInvalidation", async () => {
    // api.js 的响应拦截器对不带该标记的 401 会触发 clearAuthState →
    // wipeOfflineData，把整个队列连同草稿一起清空——这正是「401 暂停队列
    // 等待重新登录」设计要避免的。重放请求必须自带标记，让 401 落到
    // outbox 自己的暂停分支（上一条用例）。
    const send = vi.fn().mockRejectedValue(httpError(401));
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "hi" }),
      headers: {},
    });
    await flushOutbox();

    expect(send).toHaveBeenCalled();
    expect(send.mock.calls[0][0].skipAuthInvalidation).toBe(true);
  });

  it("backs off on network failures and dead-letters after max attempts", async () => {
    const send = vi.fn().mockRejectedValue(networkError());
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "hi" }),
      headers: {},
    });

    // 连续 8 次网络失败 → 第 8 次后转死信。
    for (let round = 0; round < 8; round += 1) {
      const items = await listOutboxItems();
      // 绕过退避等待：直接把 nextAttemptAt 清零模拟时间流逝。
      const { offlineStore } = await import("./db");
      const store = await offlineStore("outbox");
      await store.put({ ...items[0], nextAttemptAt: 0 });
      await flushOutbox();
    }

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("dead");
    expect(items[0].attempts).toBe(8);
    expect(send).toHaveBeenCalledTimes(8);
  });

  it("resolves 409 on update as already-applied when server content matches", async () => {
    const payload = {
      title: "same title",
      blocks: [{ block_type: "Paragraph", content: "same", sort_order: 0 }],
    };
    const send = vi.fn((config) => {
      if (config.method === "GET") {
        return Promise.resolve({ data: { title: "same title", __etag: 5, blocks: payload.blocks } });
      }
      return Promise.reject(httpError(409, { detail: "article_version_conflict" }));
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify(payload),
      headers: { "If-Match": "4" },
    });
    await flushOutbox();

    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("retains a create-scoped idempotency conflict as a reviewable item", async () => {
    // 同一 key 并发创建时，服务端 409 + detail.code=idempotency_conflict 表示
    // 胜出者已建好资源，本条是重复品。但胜出请求的上传引用同步在另一个事务，
    // 可能失败——所以不能直接删掉，要标 conflict 留给用户/后续补同步。
    const send = vi.fn().mockRejectedValue(
      httpError(409, {
        detail: { code: "idempotency_conflict", resource_type: "article", resource_id: "aa" },
      }),
    );
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/articles",
      data: JSON.stringify({ title: "offline draft", blocks: [] }),
      headers: { "Idempotency-Key": "race-key" },
      __outboxKey: "race-key",
      __outboxLocalId: "new",
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
    expect(items[0].duplicateOf).toBe("aa");
  });

  it("marks a real 409 conflict when server content differs", async () => {
    const send = vi.fn((config) => {
      if (config.method === "GET") {
        return Promise.resolve({ data: { title: "partner changed", blocks: [], __etag: 6 } });
      }
      return Promise.reject(httpError(409, { detail: "article_version_conflict" }));
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "mine", blocks: [] }),
      headers: { "If-Match": "4" },
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
  });

  it("does not enqueue FormData bodies", async () => {
    const form = new FormData();
    form.append("file", "x");
    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: form,
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("refuses to enqueue when no account is confirmed", async () => {
    // 归属必须在入队当时确定。没有 uid 的写入一旦入队，之后既不能证明属于
    // 谁，也无法安全派发——认领给谁都可能把上一个账号的内容提交出去。
    globalThis.localStorage.removeItem("love_outbox_uid");
    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "未知账号的写入" }),
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("never replays a queued write under a different account", async () => {
    // A 的离线写入在 401 暂停后保留；登录页允许不登出直接换成 B。
    // 若不校验归属，这条正文会在重放时以 B 的 cookie 提交、记在 B 名下。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "A 写的正文" }),
      headers: {},
    });

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);

    // 换成 B：A 的队列项不得被派发。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-b");
    await flushOutbox();
    expect(send).not.toHaveBeenCalled();

    const still = await listOutboxItems();
    expect(still).toHaveLength(1);
    expect(still[0].status).toBe("pending");

    // 换回 A：可以正常重放并清空。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await flushOutbox();
    expect(send).toHaveBeenCalledTimes(1);
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("never dispatches an ownerless legacy record even when no account is confirmed", async () => {
    // 归属不明的记录（升级前写入）不能因为"当前也没有 uid"就被当成匿名放行：
    // 换账号登录会先把 love_outbox_uid 清成 null，那一刻它正好匹配上，于是
    // 上一个账号的内容会用新会话提交。
    await seedOutboxItem(); // 无 ownerUid
    globalThis.localStorage.removeItem("love_outbox_uid");
    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);

    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
  });

  it("never adopts an ownerless legacy record for a later signed-in account", async () => {
    await seedOutboxItem();
    globalThis.localStorage.setItem("love_outbox_uid", "uid-b");
    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);

    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].ownerUid).toBeUndefined();
    expect(items[0].status).toBe("pending");
  });

  it("keeps queued writes ineligible while the account is unverified", async () => {
    // /v1/auth/me 失败后两个 uid key 都保持为空：此时队列里的写入必须一条
    // 都不发，否则就等于用"未验证的身份"提交了别人的内容。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "A 在 /me 失败前排队的写入" }),
      headers: {},
    });
    globalThis.localStorage.removeItem("love_outbox_uid");
    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);

    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
  });

  it("re-checks ownership at dispatch time when the account switches mid-drain", async () => {
    // nextDispatchable 读 uid 与真正发出之间还有 await。让账号在"选单之后、
    // 发送之前"翻掉：发送前的复验必须拦住这条属于 A 的写入。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "A 写的正文" }),
      headers: {},
    });

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);

    const storage = globalThis.localStorage;
    let uidReads = 0;
    vi.spyOn(storage, "getItem").mockImplementation((key) => {
      if (key !== "love_outbox_uid") return storage._data.get(key) ?? null;
      uidReads += 1;
      // 第 1 次读发生在 nextDispatchable 的归属过滤里（选到 A 的项），
      // 之后账号已经换成 B。
      return uidReads === 1 ? "uid-a" : "uid-b";
    });

    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
  });

  it("refuses queue-panel actions on records owned by another account", async () => {
    // 面板里的「重试」「覆盖服务端」会把记录重新推上派发路径，同样要过归属
    // 这道门，否则等于把手动操作当成绕过校验的后门。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "A 的写入" }),
      headers: {},
    });
    const [mine] = await listOutboxItems();

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    globalThis.localStorage.setItem("love_outbox_uid", "uid-b");

    await retryDeadItem(mine);
    await overwriteConflict(mine);
    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
  });

  it("refuses to re-queue an ownerless record through the panel", async () => {
    const id = await seedOutboxItem({ status: "dead" });
    globalThis.localStorage.setItem("love_outbox_uid", "uid-b");
    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    const [orphan] = await listOutboxItems();

    await retryDeadItem(orphan);
    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].id).toBe(id);
    expect(items[0].status).toBe("dead");
  });

  it("binds a replayed article creation to the server id it returned", async () => {
    // 离线创建第一次拿到服务端 aid 的时刻就是重放成功这一刻。不记下来，
    // 编辑器与队列后续的写操作还会按"新建"再 POST 一篇。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-1", "离线新建"));
    const send = vi.fn().mockResolvedValue({ data: { aid: "aa" } });
    setOutboxSender(send);

    await flushOutbox();

    expect(await listOutboxItems()).toHaveLength(0);
    expect(await resolveDraftServerAid("new")).toBe("aa");
  });

  it("completes an idempotency conflict once the existing article resolves", async () => {
    // 同 key 并发创建：服务端 409 带上胜出者的 resource_id。确认得到那篇文章
    // 就按「已完成」收尾（内容已在服务端），并记下本地句柄的映射，而不是
    // 留一条死信/冲突让用户重复处理。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-race", "离线新建"));
    const send = vi.fn((config) => {
      if (config.method === "GET") return Promise.resolve({ data: { aid: "aa", version: 3 } });
      return Promise.reject(
        httpError(409, {
          detail: { code: "idempotency_conflict", resource_type: "article", resource_id: "aa" },
        }),
      );
    });
    setOutboxSender(send);

    await flushOutbox();

    expect(await listOutboxItems()).toHaveLength(0);
    expect(await resolveDraftServerAid("new")).toBe("aa");
    const probe = send.mock.calls.find(([config]) => config.method === "GET");
    expect(probe[0].url).toBe("/v1/articles/aa");
    expect(probe[0].skipAuthInvalidation).toBe(true);
  });

  it("pauses instead of completing when resolving the conflict hits 401", async () => {
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-401", "离线新建"));
    const send = vi.fn((config) => {
      if (config.method === "GET") return Promise.reject(httpError(401));
      return Promise.reject(
        httpError(409, {
          detail: { code: "idempotency_conflict", resource_type: "article", resource_id: "aa" },
        }),
      );
    });
    setOutboxSender(send);

    await flushOutbox();

    expect(outboxState.authPaused.value).toBe(true);
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
    expect(await resolveDraftServerAid("new")).toBeNull();
  });

  it("keeps the reviewable conflict when the existing article cannot be confirmed", async () => {
    // 仍离线 / 资源已不存在：不能凭空认定同步完成，保留 conflict 让用户看到。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-404", "离线新建"));
    const send = vi.fn((config) => {
      if (config.method === "GET") return Promise.reject(httpError(404, { detail: "gone" }));
      return Promise.reject(
        httpError(409, {
          detail: { code: "idempotency_conflict", resource_type: "article", resource_id: "aa" },
        }),
      );
    });
    setOutboxSender(send);

    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
    expect(items[0].duplicateOf).toBe("aa");
    expect(await resolveDraftServerAid("new")).toBeNull();
  });

  it("completes a comment idempotency conflict once the winner comment is confirmed", async () => {
    // 同 key 并发提交评论：服务端留下赢家那条并回传 cid。评论没有"后续写要改键"，
    // 确认它就在这条时光轴的评论树里（内容也一致）就该当场收尾——留 conflict 等于
    // 让用户对着一条已经发出去的评论反复裁决。
    // 路由契约：GET /v1/timeline/{mid} 由 server/app/api/v1/timeline.py 的 get_moment
    // 提供，返回 MomentResponse（comments 是带 cid/content/replies 的评论树）；服务端
    // 那边有 test_single_moment_get_returns_comment_tree_and_enforces_visibility 守着
    // 同一条路径与形状，两边任一处改动都会红。桩数据刻意按该响应形状给。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await seedOutboxItem({
      kind: "moment.comment",
      method: "POST",
      url: "/v1/timeline/m1/comments",
      body: JSON.stringify({ content: "离线补的评论" }),
      ownerUid: "uid-a",
      idempotencyKey: "k-comment-race",
      resourceKey: "moment:m1",
    });
    const send = vi.fn((config) => {
      if (config.method === "GET") {
        return Promise.resolve({
          data: { id: "m1", comments: [{ cid: "other", content: "别人的", replies: [{ cid: "cc", content: "离线补的评论" }] }] },
        });
      }
      return Promise.reject(
        httpError(409, {
          detail: { code: "idempotency_conflict", resource_type: "comment", resource_id: "cc" },
        }),
      );
    });
    setOutboxSender(send);

    await flushOutbox();

    expect(await listOutboxItems()).toHaveLength(0);
    const probe = send.mock.calls.find(([config]) => config.method === "GET");
    expect(probe[0].url).toBe("/v1/timeline/m1");
    expect(probe[0].skipAuthInvalidation).toBe(true);
  });

  it("keeps the reviewable conflict when the winner comment cannot be read", async () => {
    // 仍离线 / 那条评论读不到：不认定同步完成，保留 conflict 让用户看到，
    // 绝不静默删掉唯一一份正文。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await seedOutboxItem({
      kind: "moment.comment",
      method: "POST",
      url: "/v1/timeline/m1/comments",
      body: JSON.stringify({ content: "离线补的评论" }),
      ownerUid: "uid-a",
      idempotencyKey: "k-comment-404",
      resourceKey: "moment:m1",
    });
    setOutboxSender(
      vi.fn((config) =>
        config.method === "GET"
          ? Promise.reject(httpError(404, { detail: "gone" }))
          : Promise.reject(
              httpError(409, { detail: { code: "idempotency_conflict", resource_type: "comment", resource_id: "cc" } }),
            ),
      ),
    );

    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
    expect(items[0].duplicateOf).toBe("cc");
  });

  it("keeps the conflict when the winner comment is a different text", async () => {
    // 服务端那条评论内容与本机这份不一致：说明这把 key 对应的不是同一次创作
    // （外部自带 key 复用了），收尾会抹掉用户真正没发出去的那段话。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await seedOutboxItem({
      kind: "moment.comment",
      method: "POST",
      url: "/v1/timeline/m1/comments",
      body: JSON.stringify({ content: "离线补的评论" }),
      ownerUid: "uid-a",
      idempotencyKey: "k-comment-drift",
      resourceKey: "moment:m1",
    });
    setOutboxSender(
      vi.fn((config) =>
        config.method === "GET"
          ? Promise.resolve({ data: { comments: [{ cid: "cc", content: "别的内容", replies: [] }] } })
          : Promise.reject(
              httpError(409, { detail: { code: "idempotency_conflict", resource_type: "comment", resource_id: "cc" } }),
            ),
      ),
    );

    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
  });

  it("counts 409 reconciliation read failures against the retry limit", async () => {
    // 消歧用的 GET 失败（仍离线 / 5xx）必须走普通退避记账：否则 attempts
    // 永远不涨，队列每 2 秒空转一轮，8 次上限形同虚设，用户也看不到原因。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await seedOutboxItem({
      kind: "article.update",
      method: "PUT",
      url: "/v1/articles/aa",
      body: JSON.stringify({ title: "离线改名", blocks: [] }),
      ownerUid: "uid-a",
      // 带可验证基准，才会真正发出 PUT 撞 409（无基准的更新已改走冲突流程）。
      ifMatch: "7",
      baselineKnown: true,
      resourceKey: "article:aa",
      idempotencyKey: null,
    });
    setOutboxSender(
      vi.fn((config) =>
        String(config.method).toLowerCase() === "get"
          ? Promise.reject(networkError("still offline"))
          : Promise.reject(httpError(409, { detail: "version_conflict" })),
      ),
    );

    await flushOutbox();
    const first = (await listOutboxItems())[0];
    expect(first.status).toBe("pending");
    expect(first.attempts).toBe(1);
    expect(first.nextAttemptAt).toBeGreaterThan(Date.now());
    expect(first.lastError).toBe("still offline");

    for (let round = 0; round < 12; round += 1) {
      const item = (await listOutboxItems())[0];
      if (!item || item.status !== "pending") break;
      // idb 的 store 对象绑定单次事务，每轮重新取一个句柄。
      const roundStore = await offlineStore("outbox");
      await roundStore.put({ ...item, nextAttemptAt: 0 }); // 模拟退避时间已到
      await flushOutbox();
    }

    const last = (await listOutboxItems())[0];
    expect(last.status).toBe("dead");
    expect(last.attempts).toBeGreaterThanOrEqual(8);
  });

  it("retargets a later queued creation to the resolved article instead of duplicating", async () => {
    // 第一条创建已经落到 aa（响应带回版本 3）；用户继续离线编辑又排了一条创建。
    // 第二条必须改打那篇既有文章，否则重放会在服务端多出一篇同源的重复内容。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-a", "第一版"));
    setOutboxSender(vi.fn().mockResolvedValue({ data: { aid: "aa", version: 3 } }));
    await flushOutbox();
    expect(await resolveDraftServerAid("new")).toBe("aa");

    await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), articleCreateConfig("k-b", "第二版"));
    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    await flushOutbox();

    expect(send).toHaveBeenCalledTimes(1);
    const config = send.mock.calls[0][0];
    expect(config.method).toBe("PUT");
    expect(config.url).toBe("/v1/articles/aa");
    expect(config.headers["Idempotency-Key"]).toBeUndefined();
    // 创建响应的版本就是这篇内容当前的基准：带上它，创建之后若有第三方改动
    // 会撞 409 进冲突流程，而不是被这次重放无条件盖掉（§5.2）。
    expect(config.headers["If-Match"]).toBe("3");
    expect(JSON.parse(config.data).title).toBe("第二版");
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("reads back the version for a self-created article whose create response had none", async () => {
    // 极端情况：创建响应没带版本（旧服务端）。自己刚建的那一篇允许 GET 补基准，
    // 这是 §5.2 里唯一允许"以服务端最新版本为基准"的情形。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await seedOutboxItem({
      kind: "article.create",
      method: "POST",
      url: "/v1/articles",
      body: JSON.stringify({ title: "补基准" }),
      ownerUid: "uid-a",
      localId: "new",
      resourceKey: "article:local:new",
      idempotencyKey: "k-self",
    });
    await bindDraftToServerAid("new", "aa", null);

    const send = vi.fn((config) =>
      config.method === "GET"
        ? Promise.resolve({ data: { aid: "aa", version: 11 } })
        : Promise.resolve({ data: { aid: "aa", version: 12 } }),
    );
    setOutboxSender(send);
    await flushOutbox();

    expect(send.mock.calls.map(([config]) => config.method)).toEqual(["GET", "PUT"]);
    expect(send.mock.calls[1][0].headers["If-Match"]).toBe("11");
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("binds ownership to the account at send time, not at enqueue time", async () => {
    // A 发出请求 → 登录页换成 B（love_outbox_uid 已翻掉）→ A 的请求这时才失败。
    // 入队时现读会把 A 的正文记到 B 名下并用 B 的会话提交，所以只认拦截器在
    // 发出那一刻抄下的 __outboxUid。
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    const config = {
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "A 在切换前发出的写入" }),
      headers: {},
      __outboxUid: "uid-a",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    };
    globalThis.localStorage.setItem("love_outbox_uid", "uid-b");

    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), config);
    expect(item?.ownerUid).toBe("uid-a");

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    await flushOutbox();
    expect(send).not.toHaveBeenCalled(); // B 登录期间选不中这条

    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    await flushOutbox();
    expect(send).toHaveBeenCalledTimes(1);
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("refuses a config whose owner was never captured", async () => {
    globalThis.localStorage.setItem("love_outbox_uid", "uid-a");
    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "拦截器没抄到身份的写入" }),
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("groups queue items by resource and keeps same-resource writes strictly ordered", async () => {
    // 第一条更新正在退避，第二条已到点：绝不能越过队首发第二条（顺序错乱，
    // 而且队首重试时会因为第二条已推进版本而制造假冲突）。
    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "第一版" }),
      headers: { "If-Match": "4" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "第二版" }),
      headers: { "If-Match": "5" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });

    const { offlineStore } = await import("./db");
    const store = await offlineStore("outbox");
    const items = await store.getAll();
    await store.put({ ...items[0], nextAttemptAt: Date.now() + 60000 });

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    expect(await listOutboxItems()).toHaveLength(2);
  });

  it("still dispatches a due item on another resource while one is backing off", async () => {
    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "退避中的更新" }),
      headers: { "If-Match": "4" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "另一条资源" }),
      headers: {},
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });

    const { offlineStore } = await import("./db");
    const store = await offlineStore("outbox");
    const items = await store.getAll();
    await store.put({ ...items[0], nextAttemptAt: Date.now() + 60000 });

    const send = vi.fn().mockResolvedValue({ data: {} });
    setOutboxSender(send);
    await flushOutbox();

    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0][0].url).toBe("/v1/timeline");
  });

  it("records the resource key used for per-resource ordering", async () => {
    const article = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "t" }),
      headers: { "If-Match": "4" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    expect(article.resourceKey).toBe("article:aa");

    const moment = await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "m" }),
      headers: {},
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      __outboxKey: "k-1",
    });
    expect(moment.resourceKey).toBe("moment:new:k-1");
  });

  it("conflicts instead of adopting the live version when the baseline is unknown", async () => {
    // GET 拿到的当前版本不是这份草稿的派生基准：用它当 If-Match 提交必然成功，
    // 伴侣在这段离线时间里的修改会被静默覆盖，而且全程不产生 409。所以未知
    // 基准的更新一条请求都不发，直接转冲突交给用户裁决（§5.2）。
    const send = vi.fn((config) => {
      if (config.method === "GET") return Promise.resolve({ data: { aid: "aa", version: 7 } });
      return Promise.resolve({ data: { aid: "aa" } });
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "离线改的标题" }),
      headers: {},
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await flushOutbox();

    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
    expect(items[0].lastError).toBe("baseline_unknown");
  });

  it("sends an update that carries a verifiable baseline straight away", async () => {
    const send = vi.fn().mockResolvedValue({ data: { aid: "aa", version: 8 } });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "有基准的改名" }),
      headers: { "If-Match": "7" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await flushOutbox();

    expect(send.mock.calls.map(([config]) => config.method)).toEqual(["PUT"]);
    expect(send.mock.calls[0][0].headers["If-Match"]).toBe("7");
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("freezes the rest of a resource while its conflict is unresolved", async () => {
    // 冲突后面的同资源操作不能先跑：否则用户还没处理"更新撞冲突"，紧跟的删除
    // 已经把文章删了。其它资源不受影响。
    const send = vi.fn().mockResolvedValue({ data: { aid: "aa" } });
    setOutboxSender(send);

    await seedOutboxItem({
      kind: "article.update",
      method: "PUT",
      url: "/v1/articles/aa",
      body: JSON.stringify({ title: "无基准的更新" }),
      ownerUid: "uid-default",
      resourceKey: "article:aa",
      idempotencyKey: null,
    });
    await flushOutbox();
    expect((await listOutboxItems())[0].status).toBe("conflict");

    send.mockClear();
    await seedOutboxItem({
      kind: "article.delete",
      method: "DELETE",
      url: "/v1/articles/aa",
      body: null,
      ownerUid: "uid-default",
      resourceKey: "article:aa",
      idempotencyKey: null,
    });
    await seedOutboxItem({
      kind: "moment.create",
      method: "POST",
      url: "/v1/timeline",
      body: JSON.stringify({ content: "别的资源照常同步" }),
      ownerUid: "uid-default",
      resourceKey: "moment:new:k-other",
      idempotencyKey: "k-other",
    });
    await flushOutbox();

    const sent = send.mock.calls.map(([config]) => [config.method, config.url]);
    expect(sent).toEqual([["POST", "/v1/timeline"]]);
  });

  it("declares the queue owner so a switched session cannot submit as someone else", async () => {
    // 另一个标签页把共享 Cookie 换成 B 之后，服务端比对 X-Offline-Owner 与
    // 会话账号不一致 → 403 outbox_owner_mismatch。这条必须原样留着并暂停队列，
    // 既不能用 B 的身份入库，也不能被当成失败丢掉。
    const send = vi.fn().mockRejectedValue(
      httpError(403, { detail: { code: "outbox_owner_mismatch" } }),
    );
    setOutboxSender(send);

    await seedOutboxItem({
      kind: "moment.create",
      method: "POST",
      url: "/v1/timeline",
      body: JSON.stringify({ content: "A 离线写的心情" }),
      ownerUid: "uid-default",
      resourceKey: "moment:new:k-owner",
      idempotencyKey: "k-owner",
    });
    await flushOutbox();

    expect(send.mock.calls[0][0].headers["X-Offline-Owner"]).toBe("uid-default");
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
    expect(items[0].lastError).toBe("owner_mismatch");
    expect(outboxState.authPaused.value).toBe(true);
  });

  it("keeps a tags-only change as a conflict when title and blocks already match", async () => {
    // 只看 title + blocks 会把这条误判成"首次请求已生效"而删掉，tags 改动静默丢失。
    const payload = {
      title: "same title",
      blocks: [{ block_type: "Paragraph", content: "same", sort_order: 0 }],
      tags: ["新标签"],
    };
    const send = vi.fn((config) => {
      if (config.method === "GET") {
        return Promise.resolve({
          data: { title: "same title", blocks: payload.blocks, tags: ["旧标签"], version: 6 },
        });
      }
      return Promise.reject(httpError(409, { detail: "article_version_conflict" }));
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify(payload),
      headers: { "If-Match": "4" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("conflict");
    expect(items[0].lastError).toBe("version_conflict:tags");
  });

  it("records a conflict when the server does not expose a field the payload carries", async () => {
    const send = vi.fn((config) => {
      if (config.method === "GET") return Promise.resolve({ data: { title: "t", blocks: [] } });
      return Promise.reject(httpError(409, { detail: "article_version_conflict" }));
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "t", blocks: [], cover_url: "/uploads/x.jpg" }),
      headers: { "If-Match": "4" },
      __outboxUid: "uid-default",
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items[0].status).toBe("conflict");
    expect(items[0].lastError).toBe("version_conflict:cover_unverifiable");
  });

});

describe("protected content never enters the queue", () => {
  it("refuses a write that declares password protection", async () => {
    // 判定看载荷而不是 X-Content-Password 请求头：作者/伴侣保存自己的
    // 受保护文章时前端根本不带那个头。
    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/articles",
      data: JSON.stringify({ title: "锁起来", visibility: "password_protected", blocks: [] }),
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("refuses a write that carries the access password", async () => {
    const item = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "锁起来", password: "hunter2" }),
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("still queues a write that clears protection", async () => {
    const item = await enqueueFailedRequest(matchQueueable("put", "/v1/articles/aa"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "put",
      url: "/v1/articles/aa",
      data: JSON.stringify({ title: "公开了", visibility: "public", password: "" }),
      headers: {},
    });
    expect(item).not.toBeNull();
    expect(await listOutboxItems()).toHaveLength(1);
  });

  it("refuses a protected payload handed over as an object", async () => {
    const item = await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), {
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      // 密级已确认为公开（§2.1 的入队前置声明）：这些用例测的是排队/派发，不测拒写。
      __outboxProtected: false,
      method: "post",
      url: "/v1/articles",
      data: { title: "标记需要密码", requires_password: true },
      headers: {},
    });
    expect(item).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });
});

describe("cross-tab dispatch lease", () => {
  it("leaves a queue head alone while another tab holds its lease", async () => {
    const send = vi.fn().mockResolvedValue({ data: { id: "m1" } });
    setOutboxSender(send);
    const id = await seedOutboxItem({
      kind: "moment.create",
      resourceKey: "moment:new:key-lease",
      ownerUid: globalThis.localStorage.getItem("love_outbox_uid"),
      claimedBy: "tab-someone-else",
      claimedAt: Date.now(),
    });
    expect(id).toBeTruthy();

    // 两个标签页都监听 online 事件。没有租约的话同一条会被发出去两次：先发的那条
    // 推进版本、删掉记录，后发的那条撞出一个用户从没制造过的 409。
    await flushOutbox();
    expect(send).not.toHaveBeenCalled();
    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    expect(items[0].status).toBe("pending");
    expect(items[0].claimedBy).toBe("tab-someone-else");
  });

  it("reclaims a lease whose holder looks dead", async () => {
    const send = vi.fn().mockResolvedValue({ data: { id: "m1" } });
    setOutboxSender(send);
    await seedOutboxItem({
      kind: "moment.create",
      resourceKey: "moment:new:key-stale",
      ownerUid: globalThis.localStorage.getItem("love_outbox_uid"),
      claimedBy: "tab-crashed",
      // 超过 CLAIM_TTL_MS：持有者多半已被关掉，不能让这条永远卡在别人名下。
      claimedAt: Date.now() - 91_000,
    });

    await flushOutbox();
    expect(send).toHaveBeenCalledTimes(1);
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("clears its own lease when a dispatch fails and retries later", async () => {
    const send = vi.fn().mockRejectedValue(networkError());
    setOutboxSender(send);
    await enqueueFailedRequest(matchQueueable("post", "/v1/timeline"), {
      method: "post",
      url: "/v1/timeline",
      data: JSON.stringify({ content: "退避后还要再发" }),
      headers: {},
      __outboxKey: "lease-retry",
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
    });
    await flushOutbox();

    const items = await listOutboxItems();
    expect(items).toHaveLength(1);
    // 派发结束（这里是失败退避）必须把租约还掉，否则同一条要空等一个 TTL 才能重试。
    expect(items[0].claimedBy ?? null).toBeNull();
    expect(items[0].status).toBe("pending");
    expect(items[0].attempts).toBe(1);
  });
});

describe("dead-letter freezes its own resource", () => {
  it("blocks later writes to the same resource but keeps others flowing", async () => {
    const sent = [];
    const send = vi.fn((config) => {
      sent.push(config.url);
      return Promise.resolve({ data: { __etag: 9 } });
    });
    setOutboxSender(send);

    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
      method: "put",
      url: "/v1/articles/7",
      data: JSON.stringify({ title: "这一次写没生效" }),
      headers: { "If-Match": "3" },
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      __outboxProtected: false,
    });
    const [stuck] = await listOutboxItems();
    // 重试耗尽 → dead。它占住 article:7 的队首。
    const s = await offlineStore("outbox");
    await s.put({ ...stuck, status: "dead" });
    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/7"), {
      method: "put",
      url: "/v1/articles/7",
      data: JSON.stringify({ title: "后来的改动" }),
      headers: { "If-Match": "4" },
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      __outboxProtected: false,
    });
    await enqueueFailedRequest(matchQueueable("put", "/v1/articles/8"), {
      method: "put",
      url: "/v1/articles/8",
      data: JSON.stringify({ title: "另一篇文章" }),
      headers: { "If-Match": "2" },
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
      __outboxProtected: false,
    });

    await flushOutbox();

    // 越过死信发第二条，等于把新内容盖在一段从未落库的改动之上，而用户以为两条都同步了。
    expect(sent).toEqual(["/v1/articles/8"]);
    expect(outboxState.blockedResources.value).toBe(1);
    const items = await listOutboxItems();
    expect(items.find((item) => item.id === stuck.id).status).toBe("dead");
    expect(items.filter((item) => item.resourceKey === "article:7").map((i) => i.status)).toEqual([
      "dead",
      "pending",
    ]);

    // 用户重试死信 → 冻结解除，同资源恢复按序派发。
    await retryDeadItem(stuck);
    await flushOutbox();
    expect(sent).toEqual(["/v1/articles/8", "/v1/articles/7", "/v1/articles/7"]);
    expect(outboxState.blockedResources.value).toBe(0);
    expect(await listOutboxItems()).toHaveLength(0);
  });
});

describe("protection must be bound before an article write is queued", () => {
  const base = (overrides) => ({
    method: "post",
    url: "/v1/articles",
    data: JSON.stringify({ title: "加密文章的明文正文", visibility: "private", blocks: [] }),
    headers: {},
    __outboxKey: "bind-key",
    __outboxLocalId: "new",
    __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
    ...overrides,
  });

  it("refuses an article create whose protection state was never declared", async () => {
    // 载荷只有 visibility=private（§2.1 里这是可落盘的一档），加密状态只在服务端文章行上。
    // 调用方不声明就等于状态未知：默认拒绝，而不是放行一份明文。
    expect(await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), base())).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("refuses an article create explicitly declared protected", async () => {
    expect(
      await enqueueFailedRequest(matchQueueable("post", "/v1/articles"), base({ __outboxProtected: true }))
    ).toBeNull();
    expect(await listOutboxItems()).toHaveLength(0);
  });

  it("queues the same create once the caller confirms the content is unprotected", async () => {
    const item = await enqueueFailedRequest(
      matchQueueable("post", "/v1/articles"),
      base({ __outboxProtected: false })
    );
    expect(item).not.toBeNull();
    expect(await listOutboxItems()).toHaveLength(1);
  });

  it("does not require a binding for article deletes", async () => {
    const item = await enqueueFailedRequest(matchQueueable("delete", "/v1/articles/7"), {
      method: "delete",
      url: "/v1/articles/7",
      headers: {},
      __outboxUid: globalThis.localStorage.getItem("love_outbox_uid"),
    });
    expect(item).not.toBeNull();
  });
});
