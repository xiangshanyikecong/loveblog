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

// 文章编辑草稿的本地持久化（P0）：编辑中的内容实时落 IndexedDB，断网、
// 关页、崩溃后均可恢复。与 30s 的服务端自动保存并存——本地草稿毫秒级
// 落盘且必成功，网络自动保存失败时不再等于丢稿。
//
// 草稿以明文存储（与 Android 端 Room 本地库同一密级，见设计文档 §8），
// 仅存标题/正文/封面地址等编辑态；访问密码字段永不落盘。

import { offlineStore } from "./db";

const DRAFT_PREFIX = "article:";

export function draftKeyForArticle(aid) {
  return `${DRAFT_PREFIX}${aid || "new"}`;
}

/**
 * 保存（或更新）一篇文章的本地草稿。标题与正文都为空时删除已有草稿，
 * 避免空编辑会话留下无法恢复的占位记录。
 */
export async function saveArticleDraft({
  aid,
  title,
  content,
  coverUrl = null,
  baseVersion = null,
  serverUpdatedAt = null,
}) {
  const store = await offlineStore("drafts");
  if (!store) return false;
  const key = draftKeyForArticle(aid);
  try {
    if (!String(title || "").trim() && !String(content || "").trim()) {
      await store.delete(key);
      return true;
    }
    await store.put({
      key,
      aid: aid || null,
      title: title || "",
      content: content || "",
      coverUrl: coverUrl || null,
      baseVersion: baseVersion ?? null,
      serverUpdatedAt: serverUpdatedAt ?? null,
      updatedAt: Date.now(),
    });
    return true;
  } catch {
    return false;
  }
}

/** 读取一篇文章的本地草稿；不存在或存储不可用时返回 null。 */
export async function loadArticleDraft(aid) {
  const store = await offlineStore("drafts", "readonly");
  if (!store) return null;
  try {
    return (await store.get(draftKeyForArticle(aid))) || null;
  } catch {
    return null;
  }
}

export async function removeArticleDraft(aid) {
  const store = await offlineStore("drafts");
  if (!store) return false;
  try {
    await store.delete(draftKeyForArticle(aid));
    return true;
  } catch {
    return false;
  }
}

/**
 * 恢复判定：只看**版本与内容标识**，不比较客户端与服务端时钟。
 *
 * 草稿的 `updatedAt` 来自本地 `Date.now()`，服务端的 `updated_at` 来自另一台
 * 机器；手机时钟偏几分钟就足以把结论翻转（新草稿被判成过期而不再提示，或过期
 * 草稿被判成最新而覆盖服务端的改动）。所以这里改用：
 * - 服务端版本未知（新建文章、离线时没拿到 version）：草稿有内容就提示恢复；
 * - 草稿的 `baseVersion` 与服务端当前版本不同：草稿不是从这份服务端内容派生
 *   的，无从证明它已包含服务端的改动 → 提示恢复（保存时走既有 If-Match 冲突
 *   流程，覆盖与否由用户裁决）；
 * - 版本相同：只有内容也确实不同才提示，完全一致说明草稿已经落库过。
 *
 * `serverUpdatedAt` 字段仅作诊断记录，判定不再使用它。
 */
export function draftIsWorthRestoring(
  draft,
  { serverVersion = null, savedTitle = null, savedContent = null } = {},
) {
  if (!draft) return false;
  const draftTitle = String(draft.title || "");
  const draftContent = String(draft.content || "");
  if (!draftTitle.trim() && !draftContent.trim()) return false;
  if (serverVersion == null) return true;
  if (draft.baseVersion == null || draft.baseVersion !== serverVersion) return true;
  if (savedTitle == null && savedContent == null) return false;
  return draftTitle !== String(savedTitle ?? "") || draftContent !== String(savedContent ?? "");
}

/**
 * 本地草稿是否**正好**等于刚落盘的那一份内容。
 *
 * 服务端保存成功后不能无条件删草稿：保存请求发出后用户可能继续输入，防抖
 * 写入的那份草稿比刚保存的内容更新，是唯一副本，删掉等于丢稿。只有内容与
 * 本次保存完全一致时才允许清理。只比较会写进草稿的字段（标题/正文），
 * 标签、可见性等编辑态不落草稿。
 */
export function draftMatchesSaved(draft, { title = null, content = null } = {}) {
  if (!draft) return false;
  return (
    String(draft.title || "") === String(title || "") &&
    String(draft.content || "") === String(content || "")
  );
}
