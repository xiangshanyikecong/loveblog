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

import { describe, expect, it, vi } from "vitest";

import { api, fetchArticle, logoutApi, resolveAssetUrl, setUnauthorizedHandler, withSessionCacheMark } from "./api";
import { clearPublicAssetMarks, markPublicContent } from "./offline/snapshots";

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
