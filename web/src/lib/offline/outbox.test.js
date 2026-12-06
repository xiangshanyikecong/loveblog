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

import { resetOfflineDbForTests } from "./db";
import {
  enqueueFailedRequest,
  flushOutbox,
  listOutboxItems,
  matchQueueable,
  outboxState,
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
  // 需要验证跨账号行为的用例自行覆盖这个值。
  globalThis.localStorage.setItem("love_outbox_uid", "uid-default");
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
      method: "post",
      url: "/v1/articles",
      data: JSON.stringify({ title: "hi" }),
      headers: { "Content-Type": "application/json", "Idempotency-Key": "k1" },
      __outboxKey: "k1",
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
      method: "post",
      url: "/v1/articles",
      data: JSON.stringify({ title: "offline draft", blocks: [] }),
      headers: { "Idempotency-Key": "race-key" },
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
});
