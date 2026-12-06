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
  bindDraftToServerAid,
  draftContentIsProtected,
  draftIsWorthRestoring,
  draftKeyForArticle,
  draftMatchesSaved,
  forgetDraftServerAid,
  loadArticleDraft,
  removeArticleDraft,
  resetDraftSweepForTests,
  resolveDraftServerAid,
  resolveDraftServerBinding,
  saveArticleDraft,
} from "./drafts";

// 每个用例独立一份 IndexedDB，避免用例间串数据。
// node 环境没有 localStorage；草稿键的账号段取自 love_uid（与聊天草稿同源）。
function stubLocalStorage(uid) {
  const data = new Map();
  globalThis.localStorage = {
    _data: data,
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
  // fake-indexeddb 的全局结构允许直接重置。
  globalThis.indexedDB = new IDBFactory();
  await resetOfflineDbForTests();
  resetDraftSweepForTests();
  stubLocalStorage("u1");
});

describe("article draft persistence", () => {
  it("uses a stable, account-scoped key per article route", () => {
    expect(draftKeyForArticle(undefined)).toBe("uid:u1:article:new");
    expect(draftKeyForArticle("new")).toBe("uid:u1:article:new");
    expect(draftKeyForArticle(42)).toBe("uid:u1:article:42");
    expect(draftKeyForArticle(42, "u2")).toBe("uid:u2:article:42");
  });

  it("has no draft key (and no draft) without a known account", async () => {
    // 未登录 / 离线时 /me 没成功：不知道这份草稿属于谁，就不落盘也不读。
    stubLocalStorage(null);
    expect(draftKeyForArticle("new")).toBeNull();
    expect(await saveArticleDraft({ aid: null, title: "t", content: "c" })).toBe(false);
    expect(await loadArticleDraft("new")).toBeNull();
  });

  it("partitions drafts per account", async () => {
    await saveArticleDraft({ aid: null, title: "A 的正文", content: "A 在写的东西" });

    // 换账号登录（不登出）：B 打开新建文章不得命中 A 的草稿。
    stubLocalStorage("u2");
    expect(await loadArticleDraft("new")).toBeNull();
    await saveArticleDraft({ aid: null, title: "B 的正文", content: "B 在写的东西" });

    // A 回来时自己的草稿原地还在，也没有被 B 覆盖。
    stubLocalStorage("u1");
    const restored = await loadArticleDraft("new");
    expect(restored?.title).toBe("A 的正文");
    expect(restored?.ownerUid).toBe("u1");
  });

  it("drops legacy unscoped drafts instead of adopting them", async () => {
    const store = await offlineStore("drafts");
    await store.put({ key: "article:new", aid: null, title: "旧版残留", content: "谁的？", updatedAt: 1 });

    await saveArticleDraft({ aid: null, title: "t", content: "c" });

    const keys = (await (await offlineStore("drafts", "readonly")).getAllKeys()).sort();
    expect(keys).toEqual(["uid:u1:article:new"]);
  });

  it("never stores drafts for protected articles, and clears an existing copy", async () => {
    await saveArticleDraft({ aid: 5, title: "t", content: "公开时的草稿" });
    expect(await loadArticleDraft(5)).not.toBeNull();

    // 作者把可见性改成密码保护：本机之前那份明文草稿必须一起删掉。
    expect(await saveArticleDraft({ aid: 5, title: "t", content: "改保护后的草稿", visibility: "password_protected" })).toBe(false);
    expect(await loadArticleDraft(5)).toBeNull();

    for (const visibility of ["Encrypted", "TeamWide", null]) {
      await saveArticleDraft({ aid: 6, title: "t", content: "c" });
      expect(
        await saveArticleDraft({ aid: 6, title: "t", content: "c", visibility }),
      ).toBe(visibility === null);
    }
    expect(await saveArticleDraft({ aid: 7, title: "t", content: "c", isEncrypted: true })).toBe(false);
    expect(await loadArticleDraft(6)).not.toBeNull(); // null = 字段缺失，不由 visibility 判定
    expect(await loadArticleDraft(7)).toBeNull();
  });

  it("treats unknown visibility values as protected", () => {
    expect(draftContentIsProtected({ visibility: "private" })).toBe(false);
    expect(draftContentIsProtected({ visibility: "partners_only" })).toBe(false);
    expect(draftContentIsProtected({ visibility: "Public" })).toBe(false);
    expect(draftContentIsProtected({ visibility: "PartnersOnly" })).toBe(false);
    expect(draftContentIsProtected({ visibility: "password_protected" })).toBe(true);
    expect(draftContentIsProtected({ visibility: "Encrypted" })).toBe(true);
    expect(draftContentIsProtected({ visibility: "TeamWide" })).toBe(true); // 未知 → 默认拒绝
    expect(draftContentIsProtected({ visibility: "public", isEncrypted: true })).toBe(true);
    expect(draftContentIsProtected({ visibility: "public", requiresPassword: true })).toBe(true);
  });

  it("saves and loads a draft round-trip", async () => {
    await saveArticleDraft({
      aid: null,
      title: "Hello",
      content: "# world",
      coverUrl: "/v1/uploads/x.jpg",
      baseVersion: 3,
      serverUpdatedAt: "2026-09-27T00:00:00Z",
    });

    const draft = await loadArticleDraft("new");
    expect(draft).not.toBeNull();
    expect(draft.title).toBe("Hello");
    expect(draft.content).toBe("# world");
    expect(draft.baseVersion).toBe(3);
    expect(draft.updatedAt).toBeGreaterThan(0);
  });

  it("drops the draft when both title and content are empty", async () => {
    await saveArticleDraft({ aid: 7, title: "t", content: "c" });
    expect(await loadArticleDraft(7)).not.toBeNull();

    await saveArticleDraft({ aid: 7, title: "  ", content: "" });
    expect(await loadArticleDraft(7)).toBeNull();
  });

  it("removes the draft after a successful save", async () => {
    await saveArticleDraft({ aid: 9, title: "t", content: "c" });
    await removeArticleDraft(9);
    expect(await loadArticleDraft(9)).toBeNull();
  });
});

describe("draft restore decision", () => {
  it("restores when the server version is unknown (new article / offline load)", () => {
    const draft = { title: "t", content: "c", baseVersion: 3 };
    expect(draftIsWorthRestoring(draft, {})).toBe(true);
    expect(draftIsWorthRestoring(draft, { serverVersion: null })).toBe(true);
  });

  it("restores when the draft is based on a different server version", () => {
    // 草稿的 baseVersion 与服务端当前版本不同：无法证明草稿已包含服务端的
    // 改动，必须提示恢复（保存时由 If-Match 走冲突流程）。
    const draft = { title: "t", content: "c", baseVersion: 4 };
    expect(
      draftIsWorthRestoring(draft, { serverVersion: 7, savedTitle: "t", savedContent: "c" }),
    ).toBe(true);
  });

  it("restores when the version matches but the content differs", () => {
    const draft = { title: "t", content: "改了没来得及保存", baseVersion: 7 };
    expect(
      draftIsWorthRestoring(draft, { serverVersion: 7, savedTitle: "t", savedContent: "旧内容" }),
    ).toBe(true);
  });

  it("skips the prompt when the draft is exactly what the server already has", () => {
    const draft = { title: "t", content: "same", baseVersion: 7 };
    expect(
      draftIsWorthRestoring(draft, { serverVersion: 7, savedTitle: "t", savedContent: "same" }),
    ).toBe(false);
  });

  it("ignores client-vs-server clock skew", () => {
    // 判定不再依赖时间戳：本地时钟被调到过去或未来都不改变结论。
    const behindClock = {
      title: "t",
      content: "新内容",
      baseVersion: 5,
      updatedAt: Date.parse("2020-01-01T00:00:00Z"),
      serverUpdatedAt: "2026-09-27T08:00:00Z",
    };
    expect(
      draftIsWorthRestoring(behindClock, {
        serverVersion: 9,
        savedTitle: "t",
        savedContent: "旧内容",
      }),
    ).toBe(true);

    const aheadClock = {
      title: "t",
      content: "same",
      baseVersion: 9,
      updatedAt: Date.parse("2099-01-01T00:00:00Z"),
      serverUpdatedAt: "2026-09-27T08:00:00Z",
    };
    expect(
      draftIsWorthRestoring(aheadClock, { serverVersion: 9, savedTitle: "t", savedContent: "same" }),
    ).toBe(false);
  });

  it("restores a visibility-only edit even when version and text match", () => {
    // 用户只把文章从公开改成私有，标题正文一个字没动：服务端版本也可能仍是 7。
    // 只比正文会把这份唯一未同步的改动静默删掉（§5.2）。
    const draft = { title: "t", content: "c", baseVersion: 7, visibility: "private" };
    expect(
      draftIsWorthRestoring(draft, {
        serverVersion: 7,
        savedTitle: "t",
        savedContent: "c",
        serverVisibility: "public",
      }),
    ).toBe(true);

    // 两套枚举拼法不同源，归一化后相同就不算改动。
    expect(
      draftIsWorthRestoring({ ...draft, visibility: "partners_only" }, {
        serverVersion: 7,
        savedTitle: "t",
        savedContent: "c",
        serverVisibility: "PartnersOnly",
      }),
    ).toBe(false);

    // 服务端没回可见性时，不能凭空认定"没改动"。
    expect(
      draftIsWorthRestoring(draft, { serverVersion: 7, savedTitle: "t", savedContent: "c" }),
    ).toBe(false);
  });

  it("treats a missing or empty draft as nothing to restore", () => {
    expect(draftIsWorthRestoring(null, { serverVersion: 3 })).toBe(false);
    expect(draftIsWorthRestoring(undefined, {})).toBe(false);
    expect(
      draftIsWorthRestoring({ title: "  ", content: "", baseVersion: 1 }, { serverVersion: 9 }),
    ).toBe(false);
  });
});

describe("draft cleanup guard after a successful save", () => {
  it("matches only the exact title and content that were saved", () => {
    expect(draftMatchesSaved({ title: "t", content: "c" }, { title: "t", content: "c" })).toBe(true);
  });

  it("rejects a draft holding edits newer than the saved revision", () => {
    // 保存请求发出后用户继续输入，防抖写进去的草稿比刚落盘的内容新——
    // 这份是唯一副本，判定必须为 false，编辑器才不会删键。
    expect(
      draftMatchesSaved({ title: "t", content: "c 之后又改的" }, { title: "t", content: "c" }),
    ).toBe(false);
    expect(draftMatchesSaved({ title: "改了标题", content: "c" }, { title: "t", content: "c" })).toBe(
      false,
    );
  });

  it("rejects a missing draft instead of pretending it matches", () => {
    expect(draftMatchesSaved(null, { title: "t", content: "c" })).toBe(false);
    expect(draftMatchesSaved(undefined, {})).toBe(false);
  });

  it("round-trips through IndexedDB: newest draft wins", async () => {
    await saveArticleDraft({ aid: 11, title: "t", content: "c" });
    await saveArticleDraft({ aid: 11, title: "t", content: "c 之后又改的" });

    const stored = await loadArticleDraft(11);
    expect(draftMatchesSaved(stored, { title: "t", content: "c" })).toBe(false);
    expect(draftMatchesSaved(stored, { title: "t", content: "c 之后又改的" })).toBe(true);
  });
});

describe("local draft -> server article id mapping", () => {
  const tick = () => new Promise((resolve) => setTimeout(resolve, 2));

  it("records the mapping and moves the draft key", async () => {
    await saveArticleDraft({ aid: null, title: "t", content: "离线写的正文" });

    expect(await bindDraftToServerAid("new", "aa")).toBe(true);
    expect(await resolveDraftServerAid("new")).toBe("aa");
    expect(await loadArticleDraft("new")).toBeNull();

    const moved = await loadArticleDraft("aa");
    expect(moved.content).toBe("离线写的正文");
    expect(moved.aid).toBe("aa");
  });

  it("carries the create response's version into the binding", async () => {
    // 刚建好的文章也是"有基准"的：后续更新要拿这个版本做 If-Match（§5.2）。
    await saveArticleDraft({ aid: null, title: "t", content: "c" });
    await bindDraftToServerAid("new", "aa", 3);
    expect(await resolveDraftServerBinding("new")).toEqual({ serverAid: "aa", serverVersion: 3 });
    expect(await resolveDraftServerBinding("missing")).toBeNull();
  });

  it("keeps the newer copy when the server key already has a draft", async () => {
    await saveArticleDraft({ aid: null, title: "t", content: "旧的" });
    await tick();
    await saveArticleDraft({ aid: "aa", title: "t", content: "更新的" });

    await bindDraftToServerAid("new", "aa");

    expect(await loadArticleDraft("new")).toBeNull();
    expect((await loadArticleDraft("aa")).content).toBe("更新的");
  });

  it("ignores a binding without a server id and forgets on demand", async () => {
    await saveArticleDraft({ aid: null, title: "t", content: "c" });
    expect(await bindDraftToServerAid("new", null)).toBe(false);
    expect(await resolveDraftServerAid("new")).toBeNull();

    await bindDraftToServerAid("new", "aa");
    expect(await resolveDraftServerAid("new")).toBe("aa");

    await forgetDraftServerAid("new");
    expect(await resolveDraftServerAid("new")).toBeNull();
  });

  it("treats a missing local handle as the same 'new' scope", async () => {
    await bindDraftToServerAid(null, "zz");
    expect(await resolveDraftServerAid("new")).toBe("zz");
    expect(await resolveDraftServerAid(undefined)).toBe("zz");
  });
});
