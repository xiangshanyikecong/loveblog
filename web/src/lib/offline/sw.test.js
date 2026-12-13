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

// public/sw.js 是独立的经典脚本（不进打包），这里用假 self 直接执行它的源码，
// 断言缓存规则本身：受保护内容一律不落盘，媒体只在应用显式标记公开时才缓存。
import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";

const SW_SOURCE = readFileSync(new URL("../../../public/sw.js", import.meta.url), "utf8");
const ORIGIN = "https://love.test";
const RUNTIME_CACHE = "love-node-runtime-v4";

function fakeHeaders(entries = {}) {
  const map = new Map(Object.entries(entries).map(([key, value]) => [key.toLowerCase(), value]));
  return { get: (name) => map.get(String(name).toLowerCase()) ?? null };
}

function fakeResponse({ status = 200, body = null, contentType = "application/json", jsonFails = false, headers = {} } = {}) {
  const res = {
    status,
    headers: fakeHeaders({ "content-type": contentType, ...headers }),
    clone: () => fakeResponse({ status, body, contentType, jsonFails, headers }),
    json: () => (jsonFails ? Promise.reject(new Error("not json")) : Promise.resolve(body)),
    text: () => Promise.resolve(typeof body === "string" ? body : JSON.stringify(body ?? "")),
  };
  return res;
}

function createCacheStore() {
  const entries = new Map();
  const keyOf = (req) => (typeof req === "string" ? req : req?.url);
  return {
    entries,
    async match(req) {
      return entries.get(keyOf(req));
    },
    async put(req, res) {
      entries.set(keyOf(req), res);
    },
    async delete(req) {
      entries.delete(keyOf(req));
    },
    async keys() {
      return [...entries.keys()].map((url) => ({ url }));
    },
  };
}

function createCaches(initial = {}) {
  const stores = new Map(Object.entries(initial).map(([name, cache]) => [name, cache]));
  return {
    stores,
    open(name) {
      if (!stores.has(name)) stores.set(name, createCacheStore());
      return Promise.resolve(stores.get(name));
    },
    async match(req) {
      for (const cache of stores.values()) {
        const hit = await cache.match(req);
        if (hit) return hit;
      }
      return undefined;
    },
    async delete(name) {
      return stores.delete(name);
    },
    async keys() {
      return [...stores.keys()];
    },
  };
}

function makeRequest(path, { method = "GET", headers = {}, mode = "cors" } = {}) {
  return { method, mode, url: `${ORIGIN}${path}`, headers: fakeHeaders(headers) };
}

function loadServiceWorker(fetchImpl, caches) {
  const listeners = {};
  const self = {
    location: { origin: ORIGIN },
    addEventListener: (type, handler) => {
      (listeners[type] ||= []).push(handler);
    },
    skipWaiting: () => Promise.resolve(),
    clients: {
      claim: () => Promise.resolve(),
      matchAll: () => Promise.resolve([]),
      openWindow: () => Promise.resolve(null),
    },
  };
  new Function("self", "caches", "fetch", SW_SOURCE)(self, caches, fetchImpl);
  return { listeners, self };
}

async function settle() {
  for (let round = 0; round < 5; round += 1) {
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
}

describe("service worker cache policy", () => {
  let fetchImpl;
  let caches;
  let listeners;

  beforeEach(() => {
    fetchImpl = vi.fn();
    caches = createCaches();
    listeners = loadServiceWorker(fetchImpl, caches).listeners;
  });

  async function dispatch(path, init) {
    const req = makeRequest(path, init);
    let intercepted = false;
    let pending = null;
    const waited = [];
    for (const handler of listeners.fetch || []) {
      handler({
        request: req,
        respondWith: (value) => { intercepted = true; pending = value; },
        waitUntil: (promise) => waited.push(Promise.resolve(promise)),
      });
    }
    if (!intercepted) return { intercepted: false, response: null, waited };
    return { intercepted: true, response: await pending, waited };
  }

  /** 模拟页面在 controller 缺席时也会走注册表发送的登出清库消息。 */
  async function clearOfflineCache() {
    for (const handler of listeners.message || []) {
      const waited = [];
      handler({ data: { type: "LOVE_CLEAR_OFFLINE_CACHE" }, waitUntil: (p) => waited.push(Promise.resolve(p)) });
      await Promise.all(waited);
    }
  }

  async function runtimeEntries() {
    const store = caches.stores.get(RUNTIME_CACHE);
    return store ? [...store.entries.keys()] : [];
  }

  it("never caches /uploads media the app did not mark public", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ contentType: "image/jpeg", body: null }));

    const result = await dispatch("/uploads/articles/private.jpg");

    expect(result.intercepted).toBe(false);
    expect(fetchImpl).not.toHaveBeenCalled();
    await settle();
    expect(await runtimeEntries()).toEqual([]);
  });

  it("caches media the app marked public *and* the server attested public", async () => {
    fetchImpl.mockResolvedValue(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public" } }),
    );

    const result = await dispatch("/uploads/articles/public.jpg?love_cache=public");
    expect(result.intercepted).toBe(true);
    await result.response;
    await settle();

    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(await runtimeEntries()).toEqual([`${ORIGIN}/uploads/articles/public.jpg?love_cache=public`]);
  });

  it("does not trust the app's own love_cache=public mark without server attestation", async () => {
    // 查询参数是客户端自证：已登录用户请求私有图片同样拿到 200，只认参数就会
    // 把私有媒体写进按 URL 索引、跨账号命中的缓存。服务端没发这条头 = 不缓存。
    fetchImpl.mockResolvedValue(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "private" } }),
    );

    const result = await dispatch("/uploads/articles/actually-private.jpg?love_cache=public");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  // ── /uploads/ 在线复验（nginx 那段交验注释管不到 Cache API 副本）──────────
  // 缓存命中若直接返回，服务端就收不到请求，权限收紧后旧图会一直显示。行为契约：
  // 304 才交缓存；401/403/不再 public 删副本并透传判定；只有请求发不出去才退回缓存。

  /** 先用一次正常的公开响应把副本灌进运行时缓存。 */
  async function seedPublicMediaCopy(path = "/uploads/articles/public.jpg?love_cache=public", etag = '"1-10"') {
    fetchImpl.mockResolvedValue(
      fakeResponse({
        contentType: "image/jpeg",
        headers: { "x-love-media-cache": "public", etag },
      }),
    );
    const seeded = await dispatch(path);
    await seeded.response;
    await settle();
    fetchImpl.mockReset();
    expect(await runtimeEntries()).toContain(`${ORIGIN}${path}`);
    return path;
  }

  it("revalidates a cached public image online instead of serving it blind", async () => {
    const path = await seedPublicMediaCopy();
    // 服务端两个分支都会签 `X-Love-Media-Cache`，公开的 304 也带着它（见
    // server/app/main.py 的条件请求分支排在鉴权之后）。
    fetchImpl.mockResolvedValue(
      fakeResponse({ status: 304, headers: { "x-love-media-cache": "public", etag: '"1-10"' } }),
    );

    const result = await dispatch(path);

    // 交的是缓存副本（状态 200），不是那条没有正文的 304。
    expect((await result.response).status).toBe(200);
    const probe = fetchImpl.mock.calls.at(-1);
    expect(probe[0]).toBe(`${ORIGIN}${path}`);
    expect(probe[1]?.headers?.["If-None-Match"]).toBe('"1-10"');
    expect(probe[1]?.cache).toBe("no-store");
    // 304 = 服务端确认仍然公开且内容未变，副本原地保留。
    await settle();
    expect(await runtimeEntries()).toContain(`${ORIGIN}${path}`);
  });

  it("does not trust a 304 that carries no public attestation", async () => {
    // 只有服务端明确签过 public 才算"仍然公开"。头被中间层吃掉时宁可多跑一次网络、
    // 少留一份副本，也不能凭"ETag 没变"就把图交出去并继续留着离线可用。
    const path = await seedPublicMediaCopy();
    fetchImpl
      .mockResolvedValueOnce(fakeResponse({ status: 304 }))
      .mockResolvedValueOnce(
        fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public", etag: '"1-10"' } }),
      );

    const result = await dispatch(path);
    const res = await result.response;

    expect(res.status).toBe(200);
    // seedPublicMediaCopy 末尾会 mockReset，所以这里只数复验与补看这两次。
    expect(fetchImpl).toHaveBeenCalledTimes(2);
    expect(fetchImpl.mock.calls.at(-1)[1]?.headers?.["If-None-Match"]).toBeUndefined();
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("treats a 304 marked private as a revoked copy and refetches the full body", async () => {
    // 文章改成私密不碰文件本身，`mtime-size` 那个 ETag 认不出这次变更，服务端回的
    // 就是带 `X-Love-Media-Cache: private` 的 304。直接交缓存等于把"服务端已判定
    // 不再公开"这件事跳过，断网时这张图还交得出去。
    const path = await seedPublicMediaCopy();
    fetchImpl
      .mockResolvedValueOnce(
        fakeResponse({ status: 304, headers: { "x-love-media-cache": "private", etag: '"1-10"' } }),
      )
      .mockResolvedValueOnce(
        fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "private", etag: '"1-10"' } }),
      );

    const result = await dispatch(path);
    const res = await result.response;

    // 交给页面的是补看的完整响应（有正文），不是那条 304，也不是刚被判私密的副本。
    expect(res.status).toBe(200);
    expect(res.headers.get("x-love-media-cache")).toBe("private");
    const refetch = fetchImpl.mock.calls.at(-1);
    expect(refetch[0]).toBe(`${ORIGIN}${path}`);
    expect(refetch[1]?.headers?.["If-None-Match"]).toBeUndefined();
    expect(refetch[1]?.cache).toBe("no-store");
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("does not let an earlier public response undo a purge triggered by a later 403", async () => {
    // 同一路径两条并行复验：先发出的那条在密级变更之前上路，晚发出的那条先收到 403。
    // 只删副本不立栅栏的话，那条迟到的 `public` 200 会把它原样写回去。
    const path = await seedPublicMediaCopy();
    let releaseSlow;
    const slowProbe = new Promise((resolve) => {
      releaseSlow = resolve;
    });
    fetchImpl.mockImplementationOnce(() => slowProbe);
    const first = dispatch(path);
    await settle();

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const second = await dispatch(path);
    expect((await second.response).status).toBe(403);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);

    // 变更之前发出的公开响应现在才回来。
    releaseSlow(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public", etag: '"1-10"' } }),
    );
    await first;
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("will not use the offline fallback for a copy another request just lost", async () => {
    // 栅栏期内的那次复验失败不等于"服务端还没给判定"：同路径另一条请求已经收到 403，
    // 副本已经被判死。此时交缓存等于把刚收紧权限的图再显示一次。
    const path = await seedPublicMediaCopy();
    let abandonProbe;
    const slowProbe = new Promise((_resolve, reject) => {
      abandonProbe = reject;
    });
    fetchImpl.mockImplementationOnce(() => slowProbe);
    const first = dispatch(path);
    await settle();

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const second = await dispatch(path);
    expect((await second.response).status).toBe(403);
    await settle();

    abandonProbe(new Error("NetworkError"));
    const result = await first;
    expect(result.response.type).toBe("error"); // 不是那张 cached 旧图（它的状态是 200）
    expect(result.response.status).not.toBe(200);
    await Promise.all(result.waited);
  });

  it("will not use the 5xx fallback for a copy another request just lost", async () => {
    // 5xx 本身不删副本，这点没错；但同路径刚立过栅栏时，它也不该被当成离线兜底。
    // 交出去的是服务端此刻的错误，而不是那张已撤权的旧图。
    const path = await seedPublicMediaCopy();
    let releaseSlow;
    const slowProbe = new Promise((resolve) => {
      releaseSlow = resolve;
    });
    fetchImpl.mockImplementationOnce(() => slowProbe);
    const first = dispatch(path);
    await settle();

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const second = await dispatch(path);
    expect((await second.response).status).toBe(403);
    await settle();

    releaseSlow(fakeResponse({ status: 503 }));
    const result = await first;
    expect(result.response.status).toBe(503);
    await Promise.all(result.waited);
  });

  it("will not serve a public 304 whose copy was revoked while the probe was in flight", async () => {
    // 顺序是"403 先完成、公开 304 后到达"：`304 + public` 只证明服务端处理那次请求时媒体还是
    // 公开的，它盖不住随后收到的撤权判定。副本对象早就读进内存，删除缓存条目撤不回它，
    // 所以这条分支返回前也必须查栅栏。
    const path = await seedPublicMediaCopy();
    let releaseProbe;
    const slowProbe = new Promise((resolve) => {
      releaseProbe = resolve;
    });
    fetchImpl.mockImplementationOnce(() => slowProbe);
    const first = dispatch(path);
    await settle();

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const second = await dispatch(path);
    expect((await second.response).status).toBe(403);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);

    // 撤权之后才到达的那条 304：服务端当时确实还签着 public。
    releaseProbe(fakeResponse({ status: 304, headers: { "x-love-media-cache": "public", etag: '"1-10"' } }));
    // 补看的那次普通请求给出"现在只有本人能读"的判定。
    fetchImpl.mockResolvedValueOnce(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "private", etag: '"1-10"' } }),
    );
    const result = await first;
    const res = await result.response;

    // 交出去的是刚拿到的完整响应，不是那张撤权前的旧副本（旧副本标着 public）。
    expect(res.status).toBe(200);
    expect(res.headers.get("x-love-media-cache")).toBe("private");
    const refetch = fetchImpl.mock.calls.at(-1);
    expect(refetch[0]).toBe(`${ORIGIN}${path}`);
    expect(refetch[1]?.headers?.["If-None-Match"]).toBeUndefined();
    expect(refetch[1]?.cache).toBe("no-store");
    await Promise.all(result.waited);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("still removes a late write once the fence window has lapsed and its record was pruned", async () => {
    // `isFenced` 到期时会把 `protectedFences` 里的记录删掉。若"提交后补判"只看那张表，
    // 那么只要在这之前有任何一次同路径判定把过期记录顺手清了，晚到的写入就再也认不出
    // 自己躲过了那次清理。设立时刻另存台账，保留时间远长于窗口，就是为了兜住这种顺序。
    const path = await seedPublicMediaCopy();
    const store = caches.stores.get(RUNTIME_CACHE);
    const realPut = store.put.bind(store);
    let releasePut;
    let parked = false;
    store.put = async (req, res) => {
      if (!parked) {
        parked = true;
        // 只卡住第一条写入：后面那次合法落盘要照常提交，否则测不到"清理之后又写回来"。
        await new Promise((resolve) => {
          releasePut = resolve;
        });
      }
      return realPut(req, res);
    };

    const publicImage = () =>
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public", etag: '"1-10"' } });
    fetchImpl.mockResolvedValueOnce(publicImage());
    const writer = dispatch(path);
    await settle(); // 让这条写入走到"卡在提交上"

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const revoked = await dispatch(path);
    expect((await revoked.response).status).toBe(403);
    await settle();

    const realNow = Date.now;
    try {
      // 窗口过去，并且有一次同路径判定把过期的栅栏记录删掉（`isFenced` 的清理分支）。
      Date.now = () => realNow() + 31_000;
      fetchImpl.mockResolvedValueOnce(publicImage());
      const later = await dispatch(path);
      expect((await later.response).status).toBe(200);
      await Promise.all(later.waited);
      await settle();
      expect(await runtimeEntries()).toContain(`${ORIGIN}${path}`);
    } finally {
      Date.now = realNow;
    }

    releasePut();
    const done = await writer;
    await Promise.all(done.waited);
    await settle();
    // 撤权期间上路的那次写入，提交时栅栏已经"看不见"了——台账仍然认得，副本必须不在。
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("removes a copy whose write lands after the revocation sweep already ran", async () => {
    // `deleteMediaCopies` 只删它调用那一刻快照里已有的条目。一条已通过入口栅栏检查的公开
    // 响应如果在清理之后才提交，副本就会复活，而那次检查早就过去了——只能按栅栏的设立
    // 时间在提交之后补判，并把自己刚写进去的这条删掉。
    const path = await seedPublicMediaCopy();
    const store = caches.stores.get(RUNTIME_CACHE);
    const realPut = store.put.bind(store);
    let releasePut;
    store.put = async (req, res) => {
      await new Promise((resolve) => {
        releasePut = resolve;
      });
      return realPut(req, res);
    };

    fetchImpl.mockResolvedValue(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public", etag: '"1-10"' } }),
    );
    const writer = dispatch(path);
    await settle(); // 让这条写入走到"卡在提交上"

    fetchImpl.mockResolvedValueOnce(fakeResponse({ status: 403 }));
    const revoked = await dispatch(path);
    expect((await revoked.response).status).toBe(403);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);

    releasePut();
    const done = await writer;
    await Promise.all(done.waited);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("drops the cached copy when revalidation says the image is no longer reachable", async () => {
    const path = await seedPublicMediaCopy();
    fetchImpl.mockResolvedValue(fakeResponse({ status: 403 }));

    const result = await dispatch(path);

    expect((await result.response).status).toBe(403);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("drops the cached copy when only this reader may still see the image", async () => {
    // 作者把文章改成私密：登录用户仍拿到 200，但服务端不再签发公开证明。
    // 这条 URL 的离线副本必须消失，否则断网时它照样交得出去。
    const path = await seedPublicMediaCopy();
    fetchImpl.mockResolvedValue(
      fakeResponse({
        contentType: "image/jpeg",
        headers: { "x-love-media-cache": "private", etag: '"1-10"' },
      }),
    );

    const result = await dispatch(path);

    expect((await result.response).status).toBe(200);
    await settle();
    expect(await runtimeEntries()).not.toContain(`${ORIGIN}${path}`);
  });

  it("keeps the copy when revalidation only proves the server is unhappy", async () => {
    // 5xx 不是"不许看"的判定。删副本等于把一次服务端抖动放大成离线内容丢失。
    const path = await seedPublicMediaCopy();
    fetchImpl.mockResolvedValue(fakeResponse({ status: 503 }));

    const result = await dispatch(path);

    expect((await result.response).status).toBe(200); // 仍交缓存副本
    await settle();
    expect(await runtimeEntries()).toContain(`${ORIGIN}${path}`);
  });

  it("refreshes the copy when the image is still public but has changed", async () => {
    const path = await seedPublicMediaCopy();
    fetchImpl.mockResolvedValue(
      fakeResponse({
        contentType: "image/jpeg",
        headers: { "x-love-media-cache": "public", etag: '"2-20"' },
      }),
    );

    const result = await dispatch(path);
    expect((await result.response).headers.get("etag")).toBe('"2-20"');
    await settle();
    // 新副本覆盖了旧的那份（同一路径不留两份，否则离线回退可能交出旧图）。
    const store = caches.stores.get(RUNTIME_CACHE);
    expect(store.entries.get(`${ORIGIN}${path}`).headers.get("etag")).toBe('"2-20"');
  });

  it("falls back to the cached copy only when the server cannot be reached", async () => {
    const path = await seedPublicMediaCopy();
    fetchImpl.mockRejectedValue(new Error("NetworkError"));

    const result = await dispatch(path);

    expect((await result.response).status).toBe(200);
    await settle();
    expect(await runtimeEntries()).toContain(`${ORIGIN}${path}`);
  });

  it("deletes every cached copy of a resource that turns password-protected", async () => {
    // 作者把一篇公开文章改成密码保护：拒写新副本还不够，本机之前那份明文正文必须
    fetchImpl.mockResolvedValue(fakeResponse({ body: { aid: "a1", visibility: "public" } }));
    const first = await dispatch("/api/v1/articles/a1?love_uid=u1");
    await first.response;
    await settle();
    const store = caches.stores.get(RUNTIME_CACHE);
    await store.put(
      { url: `${ORIGIN}/api/v1/articles/a1?love_uid=u2` },
      fakeResponse({ body: { aid: "a1", visibility: "public" } }),
    );
    expect(await runtimeEntries()).toHaveLength(2);

    fetchImpl.mockResolvedValue(fakeResponse({ body: { aid: "a1", visibility: "password_protected" } }));
    const second = await dispatch("/api/v1/articles/a1?love_uid=u3");
    await second.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("purges cached media when the app reports a protection change", async () => {
    // 受保护响应里已经没有配图地址了，SW 自己删不干净；应用发来 LOVE_PURGE_MEDIA_CACHE
    // 消息，把媒体副本整批清掉，并按资源标识清掉提到它的 API 副本。
    const store = await caches.open(RUNTIME_CACHE);
    await store.put(
      { url: `${ORIGIN}/uploads/articles/a1.jpg?love_cache=public` },
      fakeResponse({ contentType: "image/jpeg" }),
    );
    await store.put(
      { url: `${ORIGIN}/api/v1/articles?love_uid=u1` },
      fakeResponse({ body: { items: [{ aid: "a1", excerpt: "列表里的明文摘要" }] } }),
    );
    await store.put(
      { url: `${ORIGIN}/api/v1/albums?love_uid=u1` },
      fakeResponse({ body: { items: [{ alb_id: "b1" }] } }),
    );

    for (const handler of listeners.message || []) {
      const waited = [];
      handler({ data: { type: "LOVE_PURGE_MEDIA_CACHE", paths: [], ids: ["a1"] }, waitUntil: (p) => waited.push(Promise.resolve(p)) });
      await Promise.all(waited);
    }

    // 图片整批走，正文提到 a1 的那份列表走，与这次变更无关的相册列表留着。
    expect(await runtimeEntries()).toEqual([`${ORIGIN}/api/v1/albums?love_uid=u1`]);
  });

  it("drops list copies of a resource the moment a protected response lands", async () => {
    // 一篇文章改成密码保护：详情 URL 的副本早被删过，但列表 URL 里那条摘要是一份
    // 独立缓存。只按 URL 清理等于从列表这条路把明文留在本机（§7.1）。
    const store = await caches.open(RUNTIME_CACHE);
    await store.put(
      { url: `${ORIGIN}/api/v1/articles?love_uid=u1` },
      fakeResponse({ body: { items: [{ aid: "a1", excerpt: "旧摘要" }, { aid: "a2" }] } }),
    );
    await store.put(
      { url: `${ORIGIN}/api/v1/dashboard?love_uid=u1` },
      fakeResponse({ body: { latest_articles: [{ aid: "a9" }] } }),
    );

    fetchImpl.mockResolvedValue(fakeResponse({ body: { aid: "a1", visibility: "password_protected" } }));
    const result = await dispatch("/api/v1/articles/a1?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([`${ORIGIN}/api/v1/dashboard?love_uid=u1`]);
  });

  it("clears every JSON copy and stops re-caching when no identifier can be matched", async () => {
    // 应用认不出这次变更涉及哪个资源（载荷只暴露了访问密码）：无法界定范围就整批清
    // JSON 副本，并在短窗口内不再落 API 缓存，挡住在途的旧响应把明文写回来。
    const store = await caches.open(RUNTIME_CACHE);
    await store.put(
      { url: `${ORIGIN}/api/v1/articles?love_uid=u1` },
      fakeResponse({ body: { items: [{ aid: "zz" }] } }),
    );

    for (const handler of listeners.message || []) {
      const waited = [];
      handler({ data: { type: "LOVE_PURGE_MEDIA_CACHE", paths: [] }, waitUntil: (p) => waited.push(Promise.resolve(p)) });
      await Promise.all(waited);
    }
    expect(await runtimeEntries()).toEqual([]);

    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [] } }));
    const blocked = await dispatch("/api/v1/articles?love_uid=u1");
    await blocked.response;
    await settle();
    expect(await runtimeEntries()).toEqual([]);

    // 窗口内公开的配图同样被全局媒体栅栏挡住（既有行为：认不出范围时按最保守的一档来），
    // 30s 后自行恢复。这里只验证栅栏期间不落新副本，不追求"清完立刻还能缓存"。
    fetchImpl.mockResolvedValue(
      fakeResponse({ contentType: "image/jpeg", headers: { "x-love-media-cache": "public" } }),
    );
    const media = await dispatch("/uploads/articles/public.jpg?love_cache=public");
    await media.response;
    await settle();
    expect(await runtimeEntries()).toEqual([]);
  });

  it("fences a resource so a late in-flight response cannot re-add protected content", async () => {
    // 竞态：改保护之前发出的请求更晚落盘。判定受保护之后，这条在途响应不许再
    // 把旧正文写回缓存。
    let releaseStale;
    const stalePromise = new Promise((resolve) => {
      releaseStale = resolve;
    });
    fetchImpl.mockReturnValueOnce(stalePromise);
    const stale = dispatch("/api/v1/articles/a1?love_uid=u1");

    fetchImpl.mockResolvedValue(fakeResponse({ body: { aid: "a1", visibility: "password_protected" } }));
    const fresh = await dispatch("/api/v1/articles/a1?love_uid=u1");
    await fresh.response;
    await settle();

    releaseStale(fakeResponse({ body: { aid: "a1", visibility: "public", content: "旧正文" } }));
    await stale;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("does not cache a password-protected article response fetched without the header", async () => {
    fetchImpl.mockResolvedValue(
      fakeResponse({ body: { aid: "a1", visibility: "password_protected", blocks: [{ content: "私密正文" }] } }),
    );

    const result = await dispatch("/api/v1/articles/a1?love_uid=u1");
    expect(result.intercepted).toBe(true);
    await (await result.response).json();
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("does not cache a list whose items include protected content", async () => {
    fetchImpl.mockResolvedValue(
      fakeResponse({
        body: { items: [{ aid: "ok", visibility: "public" }, { aid: "hide", requires_password: true }], total: 2 },
      }),
    );

    const result = await dispatch("/api/v1/articles?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("does not cache a moment list whose items use the capitalized Encrypted enum", async () => {
    // Moment/Event 的可见性来自另一套枚举（Public / PartnersOnly / Encrypted），
    // 且响应没有 is_encrypted 字段——逐字比较 "password_protected" 会整份放行。
    fetchImpl.mockResolvedValue(
      fakeResponse({
        body: { items: [{ id: "m1", visibility: "Public" }, { id: "m2", visibility: "Encrypted" }] },
      }),
    );

    const result = await dispatch("/api/v1/timeline?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("fails closed on a visibility value the app does not recognize", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [{ id: "m1", visibility: "TeamWide" }] } }));

    const result = await dispatch("/api/v1/timeline?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("still caches whitelisted read-only content that is not protected", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [{ aid: "ok", visibility: "public" }], total: 1 } }));

    const result = await dispatch("/api/v1/articles?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([`${ORIGIN}/api/v1/articles?love_uid=u1`]);
  });

  it("fails closed when a whitelisted response body cannot be inspected", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ jsonFails: true }));

    const result = await dispatch("/api/v1/articles/a1?love_uid=u1");
    await result.response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("keeps the request-header exclusion for password requests", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { aid: "a1", visibility: "public" } }));

    const result = await dispatch("/api/v1/articles/a1?love_uid=u1", { headers: { "X-Content-Password": "hunter2" } });

    expect(result.intercepted).toBe(false);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("leaves API reads without an account mark completely to the network", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [] } }));

    const result = await dispatch("/api/v1/articles");

    expect(result.intercepted).toBe(false);
    expect(fetchImpl).not.toHaveBeenCalled();
    await settle();
    expect(await runtimeEntries()).toEqual([]);
  });

  it("never hands the previous account's snapshot to another account", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [{ aid: "mine", visibility: "private" }] } }));
    const first = await dispatch("/api/v1/articles?love_uid=u1");
    await first.response;
    await settle();
    expect(await runtimeEntries()).toEqual([`${ORIGIN}/api/v1/articles?love_uid=u1`]);

    // 换账号后同一 URL 命不中上一个账号的条目：断网时只能得到"没有缓存"，
    // 而不是别人的 JSON。未登录（无标记）更是完全不拦截。
    fetchImpl.mockRejectedValue(new Error("offline"));
    const other = await dispatch("/api/v1/articles?love_uid=u2");
    expect(other.intercepted).toBe(true);
    expect(await other.response).toBeUndefined();
    expect((await dispatch("/api/v1/articles")).intercepted).toBe(false);
  });

  it("drops a whitelisted response that lands after logout cleared the cache", async () => {
    let release;
    fetchImpl.mockReturnValue(new Promise((resolve) => { release = resolve; }));

    const inflight = dispatch("/api/v1/articles?love_uid=u1");
    await clearOfflineCache();
    release(fakeResponse({ body: { items: [{ aid: "ok", visibility: "public" }] } }));
    await (await inflight).response;
    await settle();

    expect(await runtimeEntries()).toEqual([]);
  });

  it("keeps the fetch event alive until the cache write finishes", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ body: { items: [{ aid: "ok", visibility: "public" }] } }));

    const result = await dispatch("/api/v1/articles?love_uid=u1");
    await result.response;
    expect(result.waited).toHaveLength(1);
    await Promise.all(result.waited);

    expect(await runtimeEntries()).toEqual([`${ORIGIN}/api/v1/articles?love_uid=u1`]);
  });

  it("purges the legacy runtime cache (which may hold protected media) on activate", async () => {
    const legacy = createCacheStore();
    await legacy.put({ url: `${ORIGIN}/uploads/old-secret.jpg` }, fakeResponse({ contentType: "image/jpeg" }));
    caches.stores.set("love-node-runtime-v1", legacy);
    caches.stores.set("love-node-runtime-v3", legacy);
    expect(await caches.keys()).toContain("love-node-runtime-v1");

    let waited = null;
    for (const handler of listeners.activate || []) {
      handler({ waitUntil: (promise) => { waited = promise; } });
    }
    await waited;

    expect(await caches.keys()).not.toContain("love-node-runtime-v1");
    expect(await caches.keys()).not.toContain("love-node-runtime-v3");
  });
});
