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
  createLocalDraftHandle,
  currentDraftUid,
  draftContentIsProtected,
  draftIsWorthRestoring,
  draftKeyForArticle,
  draftMatchesSaved,
  forgetDraftServerAid,
  isLocalDraftHandle,
  listLocalDrafts,
  loadArticleDraft,
  releaseLocalDraftHandle,
  removeArticleDraft,
  resetDraftSweepForTests,
  resolveDraftServerAid,
  resolveDraftServerBinding,
  saveArticleDraft,
  useLocalDraftHandle,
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

// 每个标签页一份 sessionStorage："同页刷新续用同一句柄、两个标签页各得一句柄"
// 这条隔离语义只能靠真按标签页隔离的存储来验证。
function stubSessionStorage() {
  const data = new Map();
  globalThis.sessionStorage = {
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
  return globalThis.sessionStorage;
}

beforeEach(async () => {
  // fake-indexeddb 的全局结构允许直接重置。
  globalThis.indexedDB = new IDBFactory();
  await resetOfflineDbForTests();
  resetDraftSweepForTests();
  stubLocalStorage("u1");
  stubSessionStorage();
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

describe("per-creation local handle", () => {
  const tick = () => new Promise((resolve) => setTimeout(resolve, 2));

  it("gives each new-article session its own draft key", async () => {
    const a = useLocalDraftHandle();
    expect(isLocalDraftHandle(a)).toBe(true);
    await saveArticleDraft({ aid: a, title: "第一篇", content: "A" });
    await tick();

    // 同一账号在另一个标签页也开了一篇新建：sessionStorage 按标签页隔离，句柄不同。
    stubSessionStorage();
    const b = useLocalDraftHandle();
    expect(b).not.toBe(a);
    await saveArticleDraft({ aid: b, title: "第二篇", content: "B" });

    // 共用 article:new 时这里只会剩一篇。
    expect(await loadArticleDraft(a)).toMatchObject({ title: "第一篇" });
    expect(await loadArticleDraft(b)).toMatchObject({ title: "第二篇" });
  });

  it("survives a reload in the same tab and resets once the article exists", () => {
    const first = useLocalDraftHandle();
    expect(useLocalDraftHandle()).toBe(first); // 刷新/恢复页面后仍找回自己那份
    releaseLocalDraftHandle(first);
    expect(useLocalDraftHandle()).not.toBe(first); // 拿到服务端 id 后，下一次新建是全新会话
  });

  it("never hands out the same handle twice", () => {
    const set = new Set(Array.from({ length: 50 }, () => createLocalDraftHandle()));
    expect(set.size).toBe(50);
  });

  it("lists unsubmitted new-article drafts so none strands", async () => {
    const a = useLocalDraftHandle();
    await saveArticleDraft({ aid: a, title: "第一篇", content: "A" });
    await tick();
    stubSessionStorage();
    const b = useLocalDraftHandle();
    await saveArticleDraft({ aid: b, title: "第二篇", content: "B" });

    // 已落到服务端 id 的文章不算"待提交新建"；别的账号的草稿更不能列出来。
    await saveArticleDraft({ aid: 77, title: "已在服务器", content: "C" });
    stubLocalStorage("u2");
    await saveArticleDraft({ aid: b, title: "别人的", content: "D" });
    stubLocalStorage("u1");

    expect((await listLocalDrafts()).map((d) => d.title)).toEqual(["第二篇", "第一篇"]);
    stubLocalStorage(null);
    expect(await listLocalDrafts()).toEqual([]);
  });

  it("drops a legacy unscoped draft when it is moved out of the way", async () => {
    // 新句柄 + 旧的 article:new 并存时，旧键仍可被读出、删除，不会变成删不掉的孤儿。
    await saveArticleDraft({ aid: null, title: "旧版新建", content: "旧" });
    const handle = useLocalDraftHandle();
    expect(await loadArticleDraft(handle)).toBeNull();
    expect((await loadArticleDraft(null))?.title).toBe("旧版新建");
    expect(await removeArticleDraft(null)).toBe(true);
    expect(await loadArticleDraft(null)).toBeNull();
  });
});

describe("draft ownership follows the editor session", () => {
  it("refuses writes from an editor bound to a previous account", async () => {
    await saveArticleDraft({ aid: 5, title: "A 的标题", content: "A 的正文", sessionUid: "u1" });

    // 另一个标签页登录了 B；A 的编辑器还开着，它的防抖保存不能挂到 B 的键上。
    stubLocalStorage("u2");
    expect(
      await saveArticleDraft({ aid: 5, title: "A 的标题", content: "A 的正文", sessionUid: "u1" }),
    ).toBe(false);
    expect(await loadArticleDraft(5)).toBeNull(); // B 视角：没有草稿
    expect(await loadArticleDraft(5, "u2")).toBeNull();
    stubLocalStorage("u1");
    expect((await loadArticleDraft(5, "u1")).title).toBe("A 的标题"); // 仍留在 A 自己的键里
  });

  it("never lets A's content land on B's key even without an explicit session uid", async () => {
    stubLocalStorage("u2");
    await saveArticleDraft({ aid: "local:x", title: "B 的", content: "B 写的" });
    stubLocalStorage("u1");
    await saveArticleDraft({ aid: "local:x", title: "A 的", content: "A 写的" });

    const keys = (await (await offlineStore("drafts", "readonly")).getAllKeys()).sort();
    expect(keys).toEqual(["uid:u1:article:local:x", "uid:u2:article:local:x"]);
    expect((await loadArticleDraft("local:x", "u1")).title).toBe("A 的");
    expect((await loadArticleDraft("local:x", "u2")).title).toBe("B 的");
  });

  it("deletes the plaintext copy even when an older write is still in flight", async () => {
    // §5.1 硬规则 4：防抖 put 与"改成密码保护"触发的拒写+删除可能交错，
    // 落地顺序必须按提交顺序，删除不能被子弹反超。
    const inflight = saveArticleDraft({ aid: 12, title: "t", content: "公开时的明文" });
    const flip = saveArticleDraft({
      aid: 12,
      title: "t",
      content: "公开时的明文",
      visibility: "password_protected",
    });
    expect(await inflight).toBe(true);
    expect(await flip).toBe(false);
    expect(await loadArticleDraft(12)).toBeNull();
  });

  it("keeps a queued removal from being resurrected by a pending write", async () => {
    const writes = [
      saveArticleDraft({ aid: 13, title: "t", content: "第一段" }),
      saveArticleDraft({ aid: 13, title: "t", content: "第二段" }),
      removeArticleDraft(13),
    ];
    await Promise.all(writes);
    expect(await loadArticleDraft(13)).toBeNull();
  });
});

describe("drafts carry every editable article field", () => {
  it("round-trips excerpt, tags, status, partnerCanEdit and isCoCreated", async () => {
    await saveArticleDraft({
      aid: 21,
      title: "t",
      content: "c",
      excerpt: "摘要",
      tags: ["旅行", "日常"],
      status: "Draft",
      partnerCanEdit: true,
      isCoCreated: false,
    });

    const draft = await loadArticleDraft(21);
    expect(draft).toMatchObject({
      excerpt: "摘要",
      tags: ["旅行", "日常"],
      status: "Draft",
      partnerCanEdit: true,
      isCoCreated: false,
    });
  });

  it("counts a metadata-only edit as worth restoring", () => {
    const base = { serverVersion: 7, savedTitle: "t", savedContent: "c" };
    const draft = { title: "t", content: "c", baseVersion: 7, tags: ["新标签"] };

    expect(draftIsWorthRestoring(draft, { ...base, serverFields: { tags: ["旧标签"] } })).toBe(true);
    expect(draftIsWorthRestoring(draft, { ...base, serverFields: { tags: ["新标签"] } })).toBe(false);
    // 逗号串与数组是同一份标签。
    expect(
      draftIsWorthRestoring({ ...draft, tags: "a, b" }, { ...base, serverFields: { tags: ["a", "b"] } }),
    ).toBe(false);
    // 旧版本写的草稿根本没有这些键：没有可丢的改动，不该每次开都弹恢复提示。
    expect(draftIsWorthRestoring({ title: "t", content: "c", baseVersion: 7 }, { ...base, serverFields: { tags: ["旧"] } })).toBe(false);

    const statusDraft = { title: "t", content: "c", baseVersion: 7, status: "Published" };
    expect(draftIsWorthRestoring(statusDraft, { ...base, serverFields: { status: "Draft" } })).toBe(true);
    expect(draftIsWorthRestoring(statusDraft, { ...base, serverFields: { status: "published" } })).toBe(false);

    const flagDraft = { title: "t", content: "c", baseVersion: 7, partnerCanEdit: false, isCoCreated: true };
    expect(draftIsWorthRestoring(flagDraft, { ...base, serverFields: { partnerCanEdit: true } })).toBe(true);
    expect(draftIsWorthRestoring(flagDraft, { ...base, serverFields: { isCoCreated: true, partnerCanEdit: false } })).toBe(false);

    const excerptDraft = { title: "t", content: "c", baseVersion: 7, excerpt: "改过的摘要" };
    expect(draftIsWorthRestoring(excerptDraft, { ...base, serverFields: { excerpt: null } })).toBe(true);
    expect(draftIsWorthRestoring({ ...excerptDraft, excerpt: "" }, { ...base, serverFields: { excerpt: null } })).toBe(false);
  });

  it("refuses to delete a draft holding a newer metadata edit", () => {
    const draft = { title: "t", content: "c", excerpt: null, tags: [], status: "Published", partnerCanEdit: false, isCoCreated: false };

    expect(draftMatchesSaved(draft, { title: "t", content: "c" })).toBe(true); // 没提交这些字段时行为不变
    expect(
      draftMatchesSaved(draft, { title: "t", content: "c", fields: { ...draft, tags: ["刚加的"] } }),
    ).toBe(false);
    expect(
      draftMatchesSaved(draft, { title: "t", content: "c", fields: { ...draft, status: "Draft" } }),
    ).toBe(false);
    expect(
      draftMatchesSaved(draft, { title: "t", content: "c", fields: { ...draft, partnerCanEdit: true } }),
    ).toBe(false);
    expect(
      draftMatchesSaved(draft, { title: "t", content: "c", fields: { ...draft, tags: ["", "  "] } }),
    ).toBe(true);
    expect(
      draftMatchesSaved(draft, { title: "t", content: "c", fields: { ...draft, excerpt: "  " } }),
    ).toBe(true);
  });

  it("exposes the session uid so callers can snapshot it at editor open", () => {
    expect(currentDraftUid()).toBe("u1");
    stubLocalStorage("u2");
    expect(currentDraftUid()).toBe("u2");
  });
});
