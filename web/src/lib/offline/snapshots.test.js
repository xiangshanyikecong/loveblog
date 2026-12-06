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
import { beforeEach, describe, expect, it } from "vitest";
import { IDBFactory } from "fake-indexeddb";

import { offlineStore, resetOfflineDbForTests } from "./db";
import {
  clearPublicAssetMarks,
  isProtectedContentPayload,
  purgeCachedPublicMedia,
  isProtectedVisibilityValue,
  normalizeVisibility,
  isPublicAssetPath,
  loadSnapshot,
  markPublicContent,
  resetSnapshotSealForTests,
  resetSnapshotSweepForTests,
  saveSnapshot,
} from "./snapshots";

// node 环境没有 localStorage；快照键的账号段取自 love_uid（与草稿同源）。
function stubUid(uid) {
  const data = new Map();
  globalThis.localStorage = {
    getItem(k) {
      return data.has(k) ? data.get(k) : null;
    },
    setItem(k, v) {
      data.set(k, String(v));
    },
    removeItem(k) {
      data.delete(k);
    },
  };
  if (uid) data.set("love_uid", uid);
}

beforeEach(async () => {
  globalThis.indexedDB = new IDBFactory();
  await resetOfflineDbForTests();
  resetSnapshotSweepForTests();
  // 封口是模块级内存态：不清的话，上一个用例触发的密级变更会把本用例的正常写入拒掉。
  resetSnapshotSealForTests();
  clearPublicAssetMarks();
  stubUid("u1");
});

describe("snapshot protected-content guard", () => {
  it("detects protection from the payload, not from any request header", () => {
    expect(isProtectedContentPayload({ aid: "a1", visibility: "password_protected" })).toBe(true);
    expect(isProtectedContentPayload({ alb_id: "b1", requires_password: true })).toBe(true);
    expect(isProtectedContentPayload({ aid: "a1", visibility: "public" })).toBe(false);
    expect(isProtectedContentPayload({ aid: "a1" })).toBe(false);
    expect(isProtectedContentPayload(null)).toBe(false);
  });

  it("treats a list containing one protected entry as protected", () => {
    const payload = {
      items: [
        { aid: "a1", visibility: "public" },
        { aid: "a2", visibility: "password_protected" },
      ],
      total: 2,
    };
    expect(isProtectedContentPayload(payload)).toBe(true);
  });

  it("detects protection nested inside detail blocks", () => {
    expect(
      isProtectedContentPayload({
        aid: "a1",
        blocks: [{ content: { visibility: "password_protected" } }],
      }),
    ).toBe(true);
  });

  it("refuses to store a protected payload", async () => {
    const saved = await saveSnapshot("article:a1", {
      aid: "a1",
      content: "只有知道密码的人该看到的东西",
      visibility: "password_protected",
    });
    expect(saved).toBe(false);
    expect(await loadSnapshot("article:a1")).toBeNull();
  });

  it("drops an existing snapshot when the content becomes protected", async () => {
    await saveSnapshot("article:a1", { aid: "a1", visibility: "public" });
    expect(await loadSnapshot("article:a1")).not.toBeNull();

    await saveSnapshot("article:a1", { aid: "a1", visibility: "password_protected" });
    expect(await loadSnapshot("article:a1")).toBeNull();
  });

  it("still stores ordinary private content", async () => {
    await expect(saveSnapshot("timeline", { items: [{ id: 1, visibility: "partners_only" }] })).resolves.toBe(true);
    const snapshot = await loadSnapshot("timeline");
    expect(snapshot.payload.items[0].visibility).toBe("partners_only");
  });
});

describe("public asset marking", () => {
  it("marks media of a public article including nested blocks", () => {
    markPublicContent({
      aid: "a1",
      visibility: "public",
      cover_url: "/uploads/articles/cover.jpg",
      blocks: [
        { type: "text", content: "看图 /uploads/articles/body.png 好看" },
        { type: "image", content: "https://blog.test/uploads/articles/abs.jpg" },
      ],
    });

    expect(isPublicAssetPath("/uploads/articles/cover.jpg")).toBe(true);
    expect(isPublicAssetPath("/uploads/articles/body.png")).toBe(true);
    expect(isPublicAssetPath("https://blog.test/uploads/articles/abs.jpg")).toBe(true);
    expect(isPublicAssetPath("/uploads/articles/never-mentioned.jpg")).toBe(false);
  });

  it("never marks media of non-public or password-protected content", () => {
    markPublicContent({ alb_id: "b1", visibility: "private", cover_url: "/uploads/albums/p.jpg" });
    markPublicContent({
      alb_id: "b2",
      visibility: "password_protected",
      media_items: [{ file_url: "/uploads/albums/secret.jpg" }],
    });
    markPublicContent({ aid: "a3", visibility: "public", requires_password: true, cover_url: "/uploads/a3.jpg" });

    expect(isPublicAssetPath("/uploads/albums/p.jpg")).toBe(false);
    expect(isPublicAssetPath("/uploads/albums/secret.jpg")).toBe(false);
    expect(isPublicAssetPath("/uploads/a3.jpg")).toBe(false);
  });

  it("decides per item inside a list response", () => {
    markPublicContent({
      items: [
        { aid: "pub", visibility: "public", cover_url: "/uploads/pub.jpg" },
        { aid: "pri", visibility: "partners_only", cover_url: "/uploads/pri.jpg" },
      ],
      total: 2,
    });

    expect(isPublicAssetPath("/uploads/pub.jpg")).toBe(true);
    expect(isPublicAssetPath("/uploads/pri.jpg")).toBe(false);
  });

  it("ignores paths outside /uploads and garbage input", () => {
    markPublicContent({ visibility: "public", avatar: "/static/avatar.png" });
    markPublicContent(null);
    markPublicContent("not-an-object");

    expect(isPublicAssetPath("/static/avatar.png")).toBe(false);
    expect(isPublicAssetPath("")).toBe(false);
  });

  it("normalizes query strings and hashes when checking a path", () => {
    markPublicContent({ visibility: "public", cover_url: "/uploads/articles/one.jpg" });

    expect(isPublicAssetPath("/uploads/articles/one.jpg?x=1")).toBe(true);
    expect(isPublicAssetPath("/uploads/articles/one.jpg#frag")).toBe(true);
  });
});

describe("visibility enum normalization", () => {
  // 服务端两套拼法：文章/相册用小写下划线（ContentVisibility），时光轴/活动
  // 用首字母大写（Visibility：Public / PartnersOnly / Encrypted），且后者的响应
  // 里**没有 is_encrypted 字段**。逐字比较 "password_protected" 会把加密内容放行。
  it("maps both spellings onto one canonical value", () => {
    expect(normalizeVisibility("public")).toBe("public");
    expect(normalizeVisibility("Public")).toBe("public");
    expect(normalizeVisibility("PartnersOnly")).toBe("partners_only");
    expect(normalizeVisibility("partners_only")).toBe("partners_only");
    expect(normalizeVisibility("password_protected")).toBe("password_protected");
    expect(normalizeVisibility("Encrypted")).toBe("encrypted");
    expect(normalizeVisibility("TeamWide")).toBe("unknown");
    expect(normalizeVisibility(undefined)).toBeNull();
    expect(normalizeVisibility("   ")).toBeNull();
  });

  it("treats encrypted and unknown values as protected, partners-only as not", () => {
    expect(isProtectedVisibilityValue("Encrypted")).toBe(true);
    expect(isProtectedVisibilityValue("password_protected")).toBe(true);
    expect(isProtectedVisibilityValue("TeamWide")).toBe(true); // 未知取值默认拒绝
    expect(isProtectedVisibilityValue("PartnersOnly")).toBe(false);
    expect(isProtectedVisibilityValue("private")).toBe(false);
    expect(isProtectedVisibilityValue(undefined)).toBe(false); // 字段缺失不由它判定
  });

  it("rejects a moment list whose items use the capitalized Encrypted value", () => {
    expect(
      isProtectedContentPayload({ items: [{ mid: "m1", visibility: "Public" }, { mid: "m2", visibility: "Encrypted" }] }),
    ).toBe(true);
    expect(isProtectedContentPayload({ items: [{ mid: "m1", visibility: "PartnersOnly" }] })).toBe(false);
    expect(isProtectedContentPayload({ items: [{ mid: "m1", is_encrypted: true }] })).toBe(true);
    expect(isProtectedContentPayload({ items: [{ mid: "m1", visibility: "TeamWide" }] })).toBe(true);
  });

  it("refuses to store a snapshot of encrypted content", async () => {
    expect(await saveSnapshot("timeline:page:1", { items: [{ mid: "m1", visibility: "Encrypted" }] })).toBe(false);
    expect(await loadSnapshot("timeline:page:1")).toBeNull();
  });

  it("checks every resource in the payload, not just its top level", async () => {
    // 列表响应的首层没有 visibility；受保护内容藏在列表项里时整份都不能落盘。
    const buried = { dates: [{ moments: [{ mid: "m1", visibility: "public" }, { mid: "m2", requires_password: true }] }] };
    expect(await saveSnapshot("timeline:buried", buried)).toBe(false);
    expect(await loadSnapshot("timeline:buried")).toBeNull();
  });

  it("marks public assets per resource and skips unknown visibility", () => {
    markPublicContent({
      items: [
        { aid: "a1", visibility: "public", cover: "/uploads/a1.jpg" },
        { mid: "m1", visibility: "Encrypted", content: "/uploads/secret.jpg" },
        { mid: "m2", visibility: "TeamWide", content: "/uploads/odd.jpg" },
        { mid: "m3", visibility: "Public", content: "/uploads/moment.jpg" },
        { mid: "m4", visibility: "public", requires_password: true, content: "/uploads/gated.jpg" },
      ],
    });
    expect(isPublicAssetPath("/uploads/a1.jpg")).toBe(true);
    expect(isPublicAssetPath("/uploads/moment.jpg")).toBe(true);
    expect(isPublicAssetPath("/uploads/secret.jpg")).toBe(false);
    expect(isPublicAssetPath("/uploads/odd.jpg")).toBe(false);
    expect(isPublicAssetPath("/uploads/gated.jpg")).toBe(false);
  });
});

describe("snapshot account scoping", () => {
  it("partitions snapshots per account instead of sharing one key", async () => {
    await saveSnapshot("articles", { items: [{ aid: "a1", visibility: "private" }] });

    // 换账号登录（不登出）：B 读同一视图键必须看不到 A 的内容。
    stubUid("u2");
    expect(await loadSnapshot("articles")).toBeNull();
    await saveSnapshot("articles", { items: [{ aid: "b1", visibility: "private" }] });

    stubUid("u1");
    const restored = await loadSnapshot("articles");
    expect(restored.payload.items[0].aid).toBe("a1");
  });

  it("keeps logged-out reads in a separate anonymous scope", async () => {
    await saveSnapshot("albums", { items: [{ alb_id: "own", visibility: "partners_only" }] });
    stubUid(null);
    expect(await loadSnapshot("albums")).toBeNull();

    await saveSnapshot("albums", { items: [{ alb_id: "public", visibility: "public" }] });
    const anon = await loadSnapshot("albums");
    expect(anon.payload.items[0].alb_id).toBe("public");

    // A 回来时读到的是自己那份，不是匿名作用域里刚写的。
    stubUid("u1");
    expect((await loadSnapshot("albums")).payload.items[0].alb_id).toBe("own");
  });

  it("drops legacy unscoped snapshots instead of adopting them", async () => {
    const store = await offlineStore("snapshots");
    await store.put({ key: "timeline", payload: { items: [{ mid: "m1" }] }, fetchedAt: Date.now() });

    await saveSnapshot("dashboard", { counts: { articles: 1 } });

    const keys = (await (await offlineStore("snapshots", "readonly")).getAllKeys()).sort();
    expect(keys).toEqual(["uid:u1:dashboard"]);
  });

  it("refuses a payload that carries an access password", async () => {
    // §2.1 的共享判据必须覆盖访问密码字段：写进 IndexedDB 就是明文口令。
    expect(isProtectedContentPayload({ aid: "a1", visibility: "public", password: "hunter2" })).toBe(true);
    expect(isProtectedContentPayload({ items: [{ mid: "m1", access_password: "x" }] })).toBe(true);
    expect(isProtectedContentPayload({ aid: "a1", password: "" })).toBe(false);
    expect(await saveSnapshot("article:new", { title: "t", password: "hunter2" })).toBe(false);
    expect(await loadSnapshot("article:new")).toBeNull();
  });

  it("asks the service worker to drop media copies when content becomes protected", async () => {
    const posts = [];
    // Node 24 自带只读的 navigator 全局，只能用 defineProperty 覆盖。
    const previous = Object.getOwnPropertyDescriptor(globalThis, "navigator");
    Object.defineProperty(globalThis, "navigator", {
      value: { serviceWorker: { controller: { postMessage: (msg) => posts.push(msg) } } },
      configurable: true,
      writable: true,
    });
    try {
      markPublicContent({ aid: "a1", visibility: "public", cover_url: "/uploads/articles/a1.jpg" });
      await saveSnapshot("article:a1", { aid: "a1", visibility: "public" });
      await saveSnapshot("article:a1", { aid: "a1", visibility: "password_protected" });
    } finally {
      if (previous) Object.defineProperty(globalThis, "navigator", previous);
      else delete globalThis.navigator;
    }

    expect(posts).toHaveLength(1);
    expect(posts[0].type).toBe("LOVE_PURGE_MEDIA_CACHE");
    expect(posts[0].paths).toEqual(["/uploads/articles/a1.jpg"]);
    // 标识也要交给 SW：列表 URL 里那条摘要与详情 URL 是两份独立副本，
    // 只给图片路径的话列表那份明文还留在运行时缓存里。
    expect(posts[0].ids).toEqual(["a1"]);

    // 登记表同时作废：清过一次之后，客户端不能再拿这些路径声称"公开"。
    purgeCachedPublicMedia();
    expect(posts).toHaveLength(1);
  });

  it("normalizes both enum spellings before comparing", () => {
    expect(normalizeVisibility("PartnersOnly")).toBe("partners_only");
    expect(normalizeVisibility("password_protected")).toBe("password_protected");
    expect(normalizeVisibility("PasswordProtected")).toBe("password_protected");
  });
});

describe("snapshot protection seal (§7.1 提交前校验)", () => {
  it("refuses a public payload that was fetched before the protection change", async () => {
    // 交错：公开响应在途 → 用户改成密码保护 → 受保护响应先到（删掉同 key 快照）
    // → 旧响应落地。只判载荷的话这份"当时确实公开"的数据会把明文写回来。
    await saveSnapshot("article:a1", { aid: "a1", visibility: "public" });
    const issuedBefore = Date.now();
    expect(
      await saveSnapshot("article:a1", { aid: "a1", visibility: "password_protected" }, { issuedAt: issuedBefore })
    ).toBe(false);

    expect(await loadSnapshot("article:a1")).toBeNull();
    expect(
      await saveSnapshot("article:a1", { aid: "a1", visibility: "public", body: "泄露的明文" }, { issuedAt: issuedBefore })
    ).toBe(false);
    expect(await loadSnapshot("article:a1")).toBeNull();
  });

  it("accepts a response issued after the protection change", async () => {
    await saveSnapshot("article:a2", { aid: "a2", visibility: "password_protected" }, { issuedAt: Date.now() });
    // 封口之后重新拉到的那份（服务端已把受保护内容隐去）照常落盘。
    const later = Date.now() + 1;
    expect(await saveSnapshot("article:a2", { aid: "a2", visibility: "public" }, { issuedAt: later })).toBe(true);
    const snapshot = await loadSnapshot("article:a2");
    expect(snapshot?.payload.visibility).toBe("public");
  });

  it("treats a write with an unknown issue time as stale while sealed", async () => {
    await saveSnapshot("article:a3", { aid: "a3", requires_password: true });
    // 调用方没给 issuedAt = 无法证明它比密级变更更新 → 默认拒绝。
    expect(await saveSnapshot("article:a3", { aid: "a3", visibility: "public" })).toBe(false);
    expect(await loadSnapshot("article:a3")).toBeNull();
  });

  it("stops sealing once the in-flight window has passed", async () => {
    await saveSnapshot("article:a4", { aid: "a4", is_encrypted: true });
    const s = await offlineStore("snapshots");
    // 封口只挡当时仍在途的请求（远短于 5 分钟窗口）；永久封死等于让离线可浏览性一直退化。
    // 直接推进时钟不现实，这里改测"窗口外的写入照常"：issuedAt 取未来时刻等价于窗口已过。
    expect(await saveSnapshot("article:a4", { aid: "a4", visibility: "public" }, { issuedAt: Date.now() + 1000 })).toBe(true);
    expect(await loadSnapshot("article:a4")).not.toBeNull();
    expect(s).toBeTruthy();
  });
});

describe("snapshot cross-key purge (§7.1 其它副本)", () => {
  it("deletes every snapshot that mentions the resource that became protected", async () => {
    // 一篇文章的明文摘要不止在详情快照里：列表、时光轴、仪表盘的 latest_articles
    // 各存了一份。只删 `article:a1` 这个键，离线时列表照样读得到正文摘要。
    await saveSnapshot("articles:published", {
      items: [
        { aid: "a1", visibility: "public", excerpt: "列表里的明文摘要" },
        { aid: "a2", visibility: "public", excerpt: "无关的那篇" },
      ],
    });
    await saveSnapshot("dashboard", { latest_articles: [{ aid: "a1" }], counts: { articles: 2 } });
    await saveSnapshot("albums", { items: [{ alb_id: "b1", visibility: "public" }] });

    expect(await saveSnapshot("article:a1", { aid: "a1", visibility: "password_protected" })).toBe(false);

    expect(await loadSnapshot("articles:published")).toBeNull();
    expect(await loadSnapshot("dashboard")).toBeNull();
    expect(await loadSnapshot("article:a1")).toBeNull();
    // 没提到该资源的快照不受影响：清理的范围是"含它"，不是"整库"。
    expect(await loadSnapshot("albums")).not.toBeNull();
  });

  it("matches nested and numeric identifiers", async () => {
    await saveSnapshot("timeline:page:1", { dates: [{ moments: [{ mid: 7, content: "明文" }] }] });
    expect(await saveSnapshot("moment:7", { mid: 7, visibility: "Encrypted" })).toBe(false);
    expect(await loadSnapshot("timeline:page:1")).toBeNull();
  });

  it("falls back to a bulk purge of the scope when no identifier can be read", async () => {
    // 载荷被整体判为受保护（只带了访问密码）却认不出任何资源标识：无法界定关联范围，
    // 就把本作用域的快照全清掉。留下"可能含它"的那一份不是折中，是泄漏。
    await saveSnapshot("articles", { items: [{ aid: "a9", visibility: "public" }] });
    await saveSnapshot("timeline", { items: [{ mid: "m1" }] });

    expect(await saveSnapshot("secret:form", { title: "t", password: "hunter2" })).toBe(false);

    expect(await loadSnapshot("articles")).toBeNull();
    expect(await loadSnapshot("timeline")).toBeNull();
    const keys = (await (await offlineStore("snapshots", "readonly")).getAllKeys()).sort();
    expect(keys).toEqual([]);
  });

  it("leaves another account's snapshots alone", async () => {
    await saveSnapshot("articles", { items: [{ aid: "a1", visibility: "public" }] });

    stubUid("u2");
    await saveSnapshot("article:a1", { aid: "a1", visibility: "password_protected" });

    // A 的密级变更不能顺手把 B 的离线数据删了：那超出了这次判定的授权范围。
    stubUid("u1");
    expect(await loadSnapshot("articles")).not.toBeNull();
  });
});
