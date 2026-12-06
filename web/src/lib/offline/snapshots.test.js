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

import { resetOfflineDbForTests } from "./db";
import {
  clearPublicAssetMarks,
  isProtectedContentPayload,
  isProtectedVisibilityValue,
  normalizeVisibility,
  isPublicAssetPath,
  loadSnapshot,
  markPublicContent,
  saveSnapshot,
} from "./snapshots";

beforeEach(async () => {
  globalThis.indexedDB = new IDBFactory();
  await resetOfflineDbForTests();
  clearPublicAssetMarks();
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
