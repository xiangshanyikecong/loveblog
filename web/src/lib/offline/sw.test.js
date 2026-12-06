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
const RUNTIME_CACHE = "love-node-runtime-v3";

function fakeHeaders(entries = {}) {
  const map = new Map(Object.entries(entries).map(([key, value]) => [key.toLowerCase(), value]));
  return { get: (name) => map.get(String(name).toLowerCase()) ?? null };
}

function fakeResponse({ status = 200, body = null, contentType = "application/json", jsonFails = false } = {}) {
  const res = {
    status,
    headers: fakeHeaders({ "content-type": contentType }),
    clone: () => fakeResponse({ status, body, contentType, jsonFails }),
    json: () => (jsonFails ? Promise.reject(new Error("not json")) : Promise.resolve(body)),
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

  it("caches media only when the app positively marked it public", async () => {
    fetchImpl.mockResolvedValue(fakeResponse({ contentType: "image/jpeg" }));

    const result = await dispatch("/uploads/articles/public.jpg?love_cache=public");
    expect(result.intercepted).toBe(true);
    await result.response;
    await settle();

    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(await runtimeEntries()).toEqual([`${ORIGIN}/uploads/articles/public.jpg?love_cache=public`]);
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
    expect(await caches.keys()).toContain("love-node-runtime-v1");

    let waited = null;
    for (const handler of listeners.activate || []) {
      handler({ waitUntil: (promise) => { waited = promise; } });
    }
    await waited;

    expect(await caches.keys()).not.toContain("love-node-runtime-v1");
  });
});
