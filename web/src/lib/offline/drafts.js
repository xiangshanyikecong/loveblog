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
// 四条硬规则（§4.2、§5.1）：
// 1. **键里带账号段**（`uid:<love_uid>:article:<aid>`）。不带账号段时，同一浏览器
//    里账号 A 留下的新建草稿会被 B 打开编辑器命中并恢复，而 §5.2 的恢复判据只是
//    "键是否存在 + 内容是否非空"，看不出这不是 B 写的。
// 2. **账号段取编辑器打开时的 uid**（`sessionUid`），写入时与当前 uid 不符即拒写。
//    否则 A 的编辑器还开着、另一标签页登录了 B，A 的防抖保存会把正文写进
//    `uid:<B>:article:…` 并把 ownerUid 记成 B，B 重开编辑器就会被提示恢复别人的稿。
// 3. **每次"新建文章"有独立句柄**（`local:<随机>`）。共用 `article:new` 时，同一账号
//    在两个标签页各写一篇，后一次保存覆盖前一次，重开只能找回一篇。
// 4. **受保护文章的草稿不落盘**：可见性是密码保护/加密（含认不出的取值）时拒写，
//    并顺手删掉本机已有的那一份——文章改成密码保护之后之前存的明文草稿不能留下。
//    判定用写入时那一刻的编辑态，所以"改成密码保护"这个动作本身也必须触发一次
//    写入（编辑器 watch 可见性/加密位），否则明文要一直躺到下次关页才被清掉。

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
// 未落库的新文章都挂在这个前缀下面，句柄本身保证同账号的多篇新建互不覆盖。
const LOCAL_HANDLE_PREFIX = "local:";

/** 分配一次"新建文章"的本地句柄；它同时充当草稿键的 aid 段与写队列的资源键。 */
export function createLocalDraftHandle() {
  const crypto = globalThis.crypto;
  if (crypto && typeof crypto.randomUUID === "function") {
    return `${LOCAL_HANDLE_PREFIX}${crypto.randomUUID()}`;
  }
  const rand = crypto && typeof crypto.getRandomValues === "function"
    ? Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16).padStart(2, "0")).join("")
    : `${Date.now().toString(16)}${Math.random().toString(16).slice(2, 10)}`;
  return `${LOCAL_HANDLE_PREFIX}${rand}`;
}

/** 这个 aid 是尚未落到服务端 id 的本地创作句柄吗？ */
export function isLocalDraftHandle(aid) {
  return typeof aid === "string" && aid.startsWith(LOCAL_HANDLE_PREFIX);
}

// "新建文章"的会话句柄存在 sessionStorage 里，而不是内存或 localStorage：
// - 内存：刷新/崩溃即丢，正是 P0 要防的场景；
// - localStorage：同一浏览器的两个标签页共享，又变回"两篇新建共用一个键"。
// sessionStorage 天然按标签页隔离，同页刷新后仍是同一个句柄，能接着找回自己那份。
const HANDLE_STORAGE_KEY = "love:draft:new-handle";
// sessionStorage 不可用（无痕/配额）时的退化句柄，仍是"每次新建一个"，只是活不过刷新。
let fallbackHandle = null;

function handleStore() {
  try {
    return globalThis.sessionStorage || null;
  } catch {
    // 无痕模式下访问 sessionStorage 会直接抛异常。
    return null;
  }
}

/**
 * 取本次"新建文章"会话的句柄；同标签页内多次调用返回同一个，换标签页各得一个。
 *
 * 存储不可用时退回一次性内存句柄：草稿仍然按句柄分键（互不覆盖），只是刷新后
 * 找不回同一份——比共用 `article:new` 让两篇互相覆盖更安全。
 */
export function useLocalDraftHandle() {
  const store = handleStore();
  if (store) {
    try {
      const existing = store.getItem(HANDLE_STORAGE_KEY);
      if (existing && existing.startsWith(LOCAL_HANDLE_PREFIX)) return existing;
      const handle = createLocalDraftHandle();
      store.setItem(HANDLE_STORAGE_KEY, handle);
      return handle;
    } catch {
      // 配额或隐私模式：落到内存句柄。
    }
  }
  if (!fallbackHandle) fallbackHandle = createLocalDraftHandle();
  return fallbackHandle;
}

/**
 * 这次创作已经拿到服务端 id，句柄使命完成：清掉它，下一次"新建文章"才是全新的一篇。
 * 不清的话，新会话会继续复用同一个键，把两篇不同的新建文章叠在同一份草稿上。
 */
export function releaseLocalDraftHandle(handle = null) {
  const store = handleStore();
  if (store) {
    try {
      const existing = store.getItem(HANDLE_STORAGE_KEY);
      // 只清"确实是这一次"的句柄；同标签页已经换过句柄（或别的写入方接管）时不动。
      if (existing && (!handle || existing === handle)) store.removeItem(HANDLE_STORAGE_KEY);
    } catch {
      // 忽略：下次进入新文章时会自动改用服务端 id 或新句柄。
    }
  }
  if (!handle || fallbackHandle === handle) fallbackHandle = null;
}

/**
 * 接着写一份**已有**的草稿：把本标签页的会话句柄换成它的句柄。
 *
 * 用户从"未提交草稿"列表里挑了另一篇新建时要用——不换句柄的话，编辑器接下来写的
 * 每份草稿都落在新句柄的键上，被选中那一篇的内容反而永远追不上。
 */
export function adoptLocalDraftHandle(handle) {
  if (!isLocalDraftHandle(handle)) return false;
  const store = handleStore();
  if (store) {
    try {
      store.setItem(HANDLE_STORAGE_KEY, handle);
    } catch {
      // 存不进去也要让本次会话用上这个句柄。
      fallbackHandle = handle;
    }
    return true;
  }
  fallbackHandle = handle;
  return true;
}

/** 草稿键用的账号标识：与聊天草稿同一个 `love_uid`（/v1/auth/me 成功后写入、登出即删）。 */
export function currentDraftUid() {
  return currentAccountUid();
}

/**
 * 本地创作句柄。
 *
 * 每次"新建文章"都带一个独立句柄（`local:<随机>`），编辑器一律经 useLocalDraftHandle()
 * 取用；这里的 "new" 只是**读/删历史遗留键**的兜底——旧版本把未落库的新文章统一写成
 * `article:new`，那些记录要能被读出并迁走，不能因为新规则而变成永远删不掉的孤儿。
 */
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

/**
 * 同一草稿键上的写操作串行执行。
 *
 * 拒写/删除与防抖写入可能交错：判据是"这一刻受保护"而删掉旧草稿时，删除之前
 * 就已经排进 IndexedDB 的那次 `put` 仍可能在删除之后落地，把明文重新填回去。
 * 靠"落地后比对序号再自我删除"挡不住反向的交错（迟到的旧 put 会把新意图刚写好
 * 的那一份删掉），所以这里按键排队：删除一定排在它之前提交的写入**之后**执行，
 * 谁后提交谁说了算。排队动作本身必须是同步的（调用方在 enqueue 之前不要 await，
 * 需要读存储的步骤挪进队列任务里），否则"同毫秒提交的写入→删除"会倒着落地。
 * 每一步自开事务——idb 的自动提交事务在 await 之后可能已关闭。
 */
const writeChain = new Map();

function enqueueDraftWrite(key, task) {
  const prev = writeChain.get(key) || Promise.resolve();
  const next = prev.then(task);
  const tail = next.catch(() => false);
  writeChain.set(key, tail);
  // 排空后丢掉这条键，Map 不随编辑过的文章数一直增长。
  tail.then(() => {
    if (writeChain.get(key) === tail) writeChain.delete(key);
  });
  return tail;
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
 *
 * `sessionUid` 是编辑器**打开时**绑定的账号；它与当前登录账号不一致说明页面已经
 * 跨越了一次切号，此时一律拒写（返回 false），A 的内容绝不能挂到 B 的键上。
 *
 * `excerpt / tags / status / partnerCanEdit / isCoCreated` 与标题正文同属编辑态
 * （§4.2）：编辑器每次写入都带上它们，只改标签或只把草稿改成发布也留得下来。
 * 访问密码（`password`）永远不在参数里——它只是**判据**（`requiresPassword`），
 * 值本身绝不落盘。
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
  excerpt = null,
  tags = null,
  status = null,
  partnerCanEdit = null,
  isCoCreated = null,
  sessionUid = null,
}) {
  const ownerUid = sessionUid || currentDraftUid();
  if (sessionUid && sessionUid !== currentDraftUid()) {
    // 编辑器属于上一个账号：后续写入全部作废，等用户重新打开编辑器。
    return false;
  }
  const key = draftKeyForArticle(aid, ownerUid);
  if (!key) return false;
  return enqueueDraftWrite(key, async () => {
    // 旧键清理排在队列**里面**：如果放在排队之前 await，第一次调用要等两轮事务、
    // 后续调用直接命中标志位返回，同一毫秒里提交的"写入→删除"就会倒着落地。
    await sweepLegacyDrafts();
    const store = await offlineStore("drafts");
    if (!store) return false;
    // 排队期间可能又切了一次号：以落地那一刻的 uid 为准再判一次。
    if (sessionUid && sessionUid !== currentDraftUid()) return false;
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
        excerpt: excerpt ?? null,
        tags: tags ?? null,
        status: status ?? null,
        partnerCanEdit: partnerCanEdit ?? null,
        isCoCreated: isCoCreated ?? null,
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
  });
}

/**
 * 读取一篇文章的本地草稿；不存在、未登录或存储不可用时返回 null。
 *
 * `sessionUid` 同 saveArticleDraft：编辑器只认自己打开时那个账号名下的草稿，
 * 切号之后重读也不会把新账号的草稿误当成手上这份的续写。
 */
export async function loadArticleDraft(aid, sessionUid = null) {
  const ownerUid = sessionUid || currentDraftUid();
  const key = draftKeyForArticle(aid, ownerUid);
  if (!key) return null;
  const store = await offlineStore("drafts", "readonly");
  if (!store) return null;
  try {
    const record = await store.get(key);
    // 键里的账号段与记录里的 ownerUid 必须同源：手改/迁移异常的记录一律视为无草稿。
    if (record && record.ownerUid && record.ownerUid !== ownerUid) return null;
    return record || null;
  } catch {
    return null;
  }
}

/**
 * 当前账号名下、尚未落到服务端 id 的"新建文章"草稿（按 `local:` 句柄存放）。
 *
 * 每次新建都分配独立句柄之后，用户可能留下一堆从没成功创建出去的草稿；
 * 新开的编辑器用的是**新**句柄，不列出来就永远找不回来。编辑器的"未提交草稿"
 * 入口靠它把候选交给用户挑选（§4.2）。
 */
export async function listLocalDrafts(uid = currentDraftUid()) {
  if (!uid) return [];
  await sweepLegacyDrafts();
  const store = await offlineStore("drafts", "readonly");
  if (!store) return [];
  try {
    const records = (await store.getAll()) || [];
    return records
      .filter(
        (record) =>
          record &&
          record.ownerUid === uid &&
          typeof record.key === "string" &&
          record.key.startsWith(`${UID_KEY_PREFIX}${uid}:${DRAFT_PREFIX}${LOCAL_HANDLE_PREFIX}`),
      )
      .sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0));
  } catch {
    return [];
  }
}

export async function removeArticleDraft(aid, uid = currentDraftUid()) {
  const key = draftKeyForArticle(aid, uid);
  if (!key) return true;
  // 与写入同队列：紧跟在防抖 put 后面的删除不能被那次 put 反过头来覆盖。
  return enqueueDraftWrite(key, async () => {
    const store = await offlineStore("drafts");
    if (!store) return false;
    try {
      await store.delete(key);
      return true;
    } catch {
      return false;
    }
  });
}


/** 归一化成可比较的文本：缺失/纯空白统一成 null。 */
function comparableText(value) {
  if (value == null) return null;
  const text = String(value).trim();
  return text === "" ? null : text;
}

/** 标签可以是数组，也可以是逗号分隔串；摊成去空白的有序数组，认不出时返回 null。 */
function comparableTags(value) {
  if (value == null) return null;
  const list = Array.isArray(value) ? value : typeof value === "string" ? value.split(",") : null;
  if (!list) return null;
  return list.map((tag) => String(tag ?? "").trim()).filter(Boolean);
}

/** 三态布尔：null/undefined 表示"这一侧没有这个信息"，不参与比较。 */
function comparableBool(value) {
  if (value === true || value === false) return value;
  if (value == null) return null;
  if (typeof value === "string") {
    const text = value.trim().toLowerCase();
    if (text === "" || text === "null") return null;
    return text === "true" || text === "1";
  }
  return Boolean(value);
}

/**
 * 草稿里的元数据是否与服务端（或刚提交的那份 payload）不一致 = 有一次没同步出去的改动。
 *
 * 只比**两侧都知道**的字段：旧版本写的草稿根本没有这些键（`in` 判存在），它不可能
 * 携带一次没落库的元数据编辑，硬比只会让每次打开都弹恢复提示。
 */
function draftMetaDiffersFrom(draft, serverFields) {
  if (!draft || !serverFields) return false;
  if ("excerpt" in serverFields && "excerpt" in draft) {
    if (comparableText(draft.excerpt) !== comparableText(serverFields.excerpt)) return true;
  }
  if ("tags" in serverFields && "tags" in draft) {
    const local = comparableTags(draft.tags);
    const remote = comparableTags(serverFields.tags);
    if (local && remote) {
      if (local.length !== remote.length || local.some((tag, i) => tag !== remote[i])) return true;
    }
  }
  if ("status" in serverFields && "status" in draft) {
    const local = comparableText(draft.status);
    const remote = comparableText(serverFields.status);
    if (local && remote && local.toLowerCase() !== remote.toLowerCase()) return true;
  }
  for (const flag of ["partnerCanEdit", "isCoCreated"]) {
    if (flag in serverFields && flag in draft) {
      const local = comparableBool(draft[flag]);
      const remote = comparableBool(serverFields[flag]);
      if (local != null && remote != null && local !== remote) return true;
    }
  }
  return false;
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
 * - 版本相同：标题/正文/可见性/元数据也确实相同才跳过，完全一致说明草稿已经落库过。
 *
 * 可见性也参与判定：草稿记的是编辑态的 `visibility`，用户只把文章从公开改成
 * 私有（没动标题正文）时，服务端版本可能确实没变（改动尚未提交），只比正文会
 * 把这份唯一未同步的改动静默删掉。受保护取值本来就不落盘（§5.1），这里能比到
 * 的一定是 public/private/partners_only 这类可落盘的可见性。
 *
 * `serverFields` 同理承载 `excerpt / tags / status / partnerCanEdit / isCoCreated`：
 * 只改摘要、只改标签、只把草稿改成发布，都是"正文没动但唯一未同步"的编辑。
 *
 * `serverUpdatedAt` 字段仅作诊断记录，判定不再使用它。
 */
export function draftIsWorthRestoring(
  draft,
  {
    serverVersion = null,
    savedTitle = null,
    savedContent = null,
    serverVisibility = null,
    serverFields = null,
  } = {},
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
  if (draftMetaDiffersFrom(draft, serverFields)) return true;
  if (savedTitle == null && savedContent == null) return false;
  return draftTitle !== String(savedTitle ?? "") || draftContent !== String(savedContent ?? "");
}

/**
 * 本地草稿是否**正好**等于刚落盘的那一份内容。
 *
 * 服务端保存成功后不能无条件删草稿：保存请求发出后用户可能继续输入，防抖
 * 写入的那份草稿比刚保存的内容更新，是唯一副本，删掉等于丢稿。只有内容与
 * 本次保存完全一致时才允许清理。`fields` 传本次真正提交的
 * `excerpt / tags / status / partnerCanEdit / isCoCreated`：标题正文相同但草稿
 * 里有一次没提交的标签改动时，删键就把那次改动删了。
 */
export function draftMatchesSaved(
  draft,
  { title = null, content = null, fields = null } = {},
) {
  if (!draft) return false;
  if (String(draft.title || "") !== String(title || "")) return false;
  if (String(draft.content || "") !== String(content || "")) return false;
  return !draftMetaDiffersFrom(draft, fields);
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

/**
 * 把草稿从 from 键搬到 to 键；两边都有时以更新的一份为准，源键让位。
 *
 * 两个键都要排队（§4.2）：搬家的同时编辑器还在往源句柄上写防抖草稿，不排队就会出现
 * "目标键写完、源键又被一次迟到的 put 复活"，下一篇新建于是继承上一句柄的旧内容。
 */
async function moveArticleDraft(fromAid, toAid) {
  const fromKey = draftKeyForArticle(fromAid);
  const toKey = draftKeyForArticle(toAid);
  if (!fromKey || fromKey === toKey) return false;
  return enqueueDraftWrite(fromKey, async () => {
    const read = await offlineStore("drafts", "readonly");
    if (!read) return false;
    const source = await read.get(fromKey);
    if (!source) return false;
    return enqueueDraftWrite(toKey, async () => {
      const store = await offlineStore("drafts");
      if (!store) return false;
      try {
        const target = await store.get(toKey);
        if (!target || (source.updatedAt || 0) >= (target.updatedAt || 0)) {
          await store.put({ ...source, key: toKey, aid: toAid || null });
        }
        await store.delete(fromKey);
        return true;
      } catch {
        return false;
      }
    });
  });
}
