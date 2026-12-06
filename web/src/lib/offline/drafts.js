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
//
// 两条硬规则（§4.2、§5.1）：
// 1. **键里带账号段**（`uid:<love_uid>:article:<aid>`）。不带账号段时，同一浏览器
//    里账号 A 留下的新建草稿会被 B 打开编辑器命中并恢复，而 §5.2 的恢复判据只是
//    "键是否存在 + 内容是否非空"，看不出这不是 B 写的。
// 2. **受保护文章的草稿不落盘**：可见性是密码保护/加密（含认不出的取值）时拒写，
//    并顺手删掉本机已有的那一份——文章改成密码保护之后，之前存的明文草稿不能留下。

import {
  currentAccountUid,
  forgetIdMapping,
  lookupIdMapping,
  lookupIdMappingRecord,
  offlineStore,
  rememberIdMapping,
} from "./db";
import { isProtectedVisibilityValue, normalizeVisibility, purgeCachedPublicMedia } from "./snapshots";

const DRAFT_PREFIX = "article:";
const ARTICLE_ID_KIND = "article";
const UID_KEY_PREFIX = "uid:";

/** 草稿键用的账号标识：与聊天草稿同一个 `love_uid`（/v1/auth/me 成功后写入、登出即删）。 */
function currentDraftUid() {
  return currentAccountUid();
}

/** 本地创作句柄：未落库的新文章统一用 "new"，与草稿键保持同构。 */
function normalizeLocalAid(aid) {
  return aid == null || aid === "" ? "new" : String(aid);
}

/**
 * 草稿主键。**拿不到 uid 时返回 null**——不知道这份草稿属于谁就不落盘也不读，
 * 共享电脑上宁可少存一次自动保存（服务端 30s 自动保存与写入队列仍是兜底），
 * 也不能让下一个人打开编辑器看到上一个人在写什么。
 */
export function draftKeyForArticle(aid, uid = currentDraftUid()) {
  if (!uid) return null;
  return `${UID_KEY_PREFIX}${uid}:${DRAFT_PREFIX}${normalizeLocalAid(aid)}`;
}

/** 这份编辑态是否属于「正文绝不落盘」的一类（§5.1）。未知可见性按受保护处理。 */
export function draftContentIsProtected({ visibility = null, isEncrypted = false, requiresPassword = false } = {}) {
  if (isEncrypted === true || requiresPassword === true) return true;
  return isProtectedVisibilityValue(visibility);
}

// 旧版本（键不带账号段）残留的草稿：不迁移、不认领，见到就删。
// 把 `article:new` 迁进某个账号，等于在换账号后把 A 的正文交给 B。
let legacyDraftSwept = false;

/** 仅测试用：让清理标记回到"本次会话还没扫过"，用例之间互不影响。 */
export function resetDraftSweepForTests() {
  legacyDraftSwept = false;
}

async function sweepLegacyDrafts() {
  if (legacyDraftSwept) return;
  legacyDraftSwept = true;
  try {
    // 两个独立事务：idb 的自动提交事务在 `await` 之后可能已经关闭，
    // 拿同一个 store 先 getAllKeys 再 delete 会撞上 TransactionInactiveError。
    const read = await offlineStore("drafts", "readonly");
    if (!read) return;
    const keys = (await read.getAllKeys()) || [];
    const stale = keys.filter((key) => typeof key === "string" && !key.startsWith(UID_KEY_PREFIX));
    if (!stale.length) return;
    const write = await offlineStore("drafts");
    if (!write) return;
    await Promise.all(stale.map((key) => write.delete(key)));
  } catch {
    // 清理失败不影响草稿主流程；下一次写入再试。
    legacyDraftSwept = false;
  }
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
  visibility = null,
  isEncrypted = false,
  requiresPassword = false,
}) {
  // 先清旧键再开写入事务：同一 store 上叠两个读写事务只会有一个是白等。
  await sweepLegacyDrafts();
  const store = await offlineStore("drafts");
  if (!store) return false;
  const ownerUid = currentDraftUid();
  const key = draftKeyForArticle(aid, ownerUid);
  if (!key) return false;
  try {
    if (draftContentIsProtected({ visibility, isEncrypted, requiresPassword })) {
      // 受保护内容拒写，同时清掉旧副本（§5.1）；SW 那边当年存过的公开配图也一起请它清掉。
      await store.delete(key);
      purgeCachedPublicMedia();
      return false;
    }
    if (!String(title || "").trim() && !String(content || "").trim()) {
      await store.delete(key);
      return true;
    }
    await store.put({
      key,
      ownerUid,
      aid: aid || null,
      title: title || "",
      content: content || "",
      coverUrl: coverUrl || null,
      baseVersion: baseVersion ?? null,
      serverUpdatedAt: serverUpdatedAt ?? null,
      visibility: visibility ?? null,
      isEncrypted: Boolean(isEncrypted),
      updatedAt: Date.now(),
    });
    return true;
  } catch {
    return false;
  }
}

/** 读取一篇文章的本地草稿；不存在、未登录或存储不可用时返回 null。 */
export async function loadArticleDraft(aid) {
  const store = await offlineStore("drafts", "readonly");
  if (!store) return null;
  const ownerUid = currentDraftUid();
  const key = draftKeyForArticle(aid, ownerUid);
  if (!key) return null;
  try {
    const record = await store.get(key);
    // 键里的账号段与记录里的 ownerUid 必须同源：手改/迁移异常的记录一律视为无草稿。
    if (record && record.ownerUid && record.ownerUid !== ownerUid) return null;
    return record || null;
  } catch {
    return null;
  }
}

export async function removeArticleDraft(aid) {
  const store = await offlineStore("drafts");
  if (!store) return false;
  const key = draftKeyForArticle(aid);
  if (!key) return true;
  try {
    await store.delete(key);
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
 * - 版本相同：标题/正文/可见性也确实相同才跳过，完全一致说明草稿已经落库过。
 *
 * 可见性也参与判定：草稿记的是编辑态的 `visibility`，用户只把文章从公开改成
 * 私有（没动标题正文）时，服务端版本可能确实没变（改动尚未提交），只比正文会
 * 把这份唯一未同步的改动静默删掉。受保护取值本来就不落盘（§5.1），这里能比到
 * 的一定是 public/private/partners_only 这类可落盘的可见性。
 *
 * `serverUpdatedAt` 字段仅作诊断记录，判定不再使用它。
 */
export function draftIsWorthRestoring(
  draft,
  { serverVersion = null, savedTitle = null, savedContent = null, serverVisibility = null } = {},
) {
  if (!draft) return false;
  const draftTitle = String(draft.title || "");
  const draftContent = String(draft.content || "");
  if (!draftTitle.trim() && !draftContent.trim()) return false;
  if (serverVersion == null) return true;
  if (draft.baseVersion == null || draft.baseVersion !== serverVersion) return true;
  const draftVisibility = draft.visibility == null ? null : String(draft.visibility);
  const remoteVisibility = serverVisibility == null ? null : String(serverVisibility);
  if (draftVisibility && remoteVisibility) {
    // 两边枚举拼法不同源（文章小写下划线），比较前统一归一化。
    if (normalizeVisibility(draftVisibility) !== normalizeVisibility(remoteVisibility)) return true;
  }
  if (savedTitle == null && savedContent == null) return false;
  return draftTitle !== String(savedTitle ?? "") || draftContent !== String(savedContent ?? "");
}

/**
 * 本地草稿是否**正好**等于刚落盘的那一份内容。
 *
 * 服务端保存成功后不能无条件删草稿：保存请求发出后用户可能继续输入，防抖
 * 写入的那份草稿比刚保存的内容更新，是唯一副本，删掉等于丢稿。只有内容与
 * 本次保存完全一致时才允许清理。这里只比标题/正文：标签与可见性确实也会
 * 落草稿（§4.2），但服务端保存成功后响应里带的是**已生效**的那一份，标题正文
 * 相同而可见性不同的情况由 §5.2 的恢复判据兜住，不影响"能否删键"的判定。
 */
export function draftMatchesSaved(draft, { title = null, content = null } = {}) {
  if (!draft) return false;
  return (
    String(draft.title || "") === String(title || "") &&
    String(draft.content || "") === String(content || "")
  );
}

// ---- 本地草稿 → 服务端文章 id 的映射 ----
//
// 离线创建的文章要等写队列重放成功（或幂等冲突返回既有资源）才知道服务端 aid。
// 在这段时间里编辑器仍然把这次创作当作"新建"，后续保存会继续 POST，队列里也
// 会积出多条同内容的创建——结果就是重复入库。所以解析出服务端 id 之后，先把
// 「草稿句柄 → 服务端 id」写进 IndexedDB，并把草稿键从 article:new 迁到
// article:<aid>；编辑器和队列后续的写操作都按这个映射改走服务端真实 id。

/**
 * 记录映射并迁移草稿键；服务端 id 缺失或与本地句柄相同时什么都不做。
 *
 * `serverVersion` 是创建响应带回的服务端版本号，队列把它当后续更新的
 * `If-Match`（§5.2）：刚建好的那一篇也是"有基准"的，不带版本就等于放弃乐观锁，
 * 创建与更新之间若有第三方改动会被静默覆盖。
 */
export async function bindDraftToServerAid(localAid, serverAid, serverVersion = null) {
  const from = normalizeLocalAid(localAid);
  const to = serverAid == null || serverAid === "" ? null : String(serverAid);
  if (!to || from === to) return false;
  const mapped = await rememberIdMapping(ARTICLE_ID_KIND, from, to, { serverVersion });
  await moveArticleDraft(from, to);
  return mapped;
}

/** 查这次本地创作最终落在服务端的哪个 aid；没有映射时返回 null。 */
export async function resolveDraftServerAid(localAid) {
  return lookupIdMapping(ARTICLE_ID_KIND, normalizeLocalAid(localAid));
}

/**
 * 同上，但带回映射记录的 `serverVersion`，供队列把创建后的更新接上乐观锁。
 * 账号身份未知或映射属于别人时返回 null（db.js 的键作用域已挡住，这里是二次校验）。
 */
export async function resolveDraftServerBinding(localAid) {
  const record = await lookupIdMappingRecord(ARTICLE_ID_KIND, normalizeLocalAid(localAid));
  if (!record) return null;
  return { serverAid: record.serverId ?? null, serverVersion: record.serverVersion ?? null };
}

/** 映射已被消费（编辑器已接管服务端 id）后删除，避免认领给下一次新建。 */
export async function forgetDraftServerAid(localAid) {
  return forgetIdMapping(ARTICLE_ID_KIND, normalizeLocalAid(localAid));
}

/** 把草稿从 from 键搬到 to 键；两边都有时以更新的一份为准，源键让位。 */
async function moveArticleDraft(fromAid, toAid) {
  const fromKey = draftKeyForArticle(fromAid);
  const toKey = draftKeyForArticle(toAid);
  if (fromKey === toKey) return false;
  const store = await offlineStore("drafts");
  if (!store) return false;
  try {
    const source = await store.get(fromKey);
    if (!source) return false;
    const target = await store.get(toKey);
    if (!target || (source.updatedAt || 0) >= (target.updatedAt || 0)) {
      await store.put({ ...source, key: toKey, aid: toAid || null });
    }
    await store.delete(fromKey);
    return true;
  } catch {
    return false;
  }
}
