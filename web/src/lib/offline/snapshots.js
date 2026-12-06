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

// 只读快照（P2）：视图拉取成功后把响应 JSON 存进 IndexedDB；离线或请求
// 失败时读回最近一份，让关键页面（首页/时光轴/文章/相册）离线可浏览，
// 并通过返回的 fetchedAt 显示「离线数据 · 保存于 HH:mm」。
//
// 与 SW 运行时缓存的分工：SW 缓存在 HTTP 层兜底（页面无须感知）；本模块
// 在应用层提供"明知是旧数据"的显式降级展示。两侧互为冗余。
//
// 隐私边界：只允许写入白名单 key（情侣双方的私有内容），与 sw.js 的
// API_READONLY_CACHE 同一范围；密码保护内容与「一起听」数据绝不入快照。
//
// 「密码保护」的判定只看**数据本身**（visibility / requires_password 字段），
// 不看 X-Content-Password 请求头：作者与伴侣访问自己的受保护内容时前端不会
// 带该头，靠头判断等于没判。同一判定也用于登记「确认公开」的资源，见下。

import { currentAccountUid, offlineStore } from "./db";

const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000; // 快照最长保留 7 天

/** 服务端可见性枚举里唯一表示「需要密码才能看」的值。 */
const PROTECTED_VISIBILITY = "password_protected";

// 写入载荷里可能带访问密码的字段名（ArticleEditorView 保存密码保护文章时会把
// 密码放进 payload.password）。这些字段的值绝不进 IndexedDB——落盘就是明文口令。
const ACCESS_PASSWORD_FIELDS = ["password", "access_password", "content_password"];

/** 快照键的账号段前缀（与 drafts.js 的草稿键同构）。 */
const UID_SEGMENT = "uid:";

// ---- 可见性枚举归一化（设计文档 §2.1、§7.1）----
//
// 服务端有两套拼法：文章/相册用小写下划线（ContentVisibility：private /
// partners_only / guest_viewable / public / password_protected），时光轴与
// 活动用首字母大写（Visibility：Public / PartnersOnly / Encrypted），而且
// 后者的响应**没有 is_encrypted 字段**——加密状态只写在 visibility 里。
// 逐字比较 `=== "password_protected"` 会把 "Encrypted" 判成可落盘内容。
// 所以判定前先归一化：压小写、去掉下划线/空格/连字符，再查别名表。
const VISIBILITY_ALIASES = {
  private: "private",
  partnersonly: "partners_only",
  partneronly: "partners_only",
  guestviewable: "guest_viewable",
  public: "public",
  passwordprotected: PROTECTED_VISIBILITY,
  // 时光轴/活动的「加密」与文章的密码保护同一密级：内容只对能解密的一方可见。
  encrypted: "encrypted",
};

/**
 * 把任意来源的可见性取值压成规范值。字段缺失（不是字符串）返回 null；
 * 认不出的字符串返回 "unknown"——调用方必须把 "unknown" 当作受保护处理
 * （默认拒绝），这样服务端新增枚举值时不会因为前端漏改而把内容写进本机。
 */
export function normalizeVisibility(value) {
  if (typeof value !== "string") return null;
  const key = value.trim().toLowerCase().replace(/[\s_-]+/g, "");
  if (!key) return null;
  return VISIBILITY_ALIASES[key] ?? "unknown";
}

/** 该 visibility 是否属于「本机绝不落盘」的一类（含未知取值，默认拒绝）。 */
export function isProtectedVisibilityValue(value) {
  const normalized = normalizeVisibility(value);
  if (normalized === null) return false; // 字段不存在时不由 visibility 判定
  return normalized === PROTECTED_VISIBILITY || normalized === "encrypted" || normalized === "unknown";
}

/**
 * 载荷里是否带了访问密码字段（值为非空字符串）。
 *
 * 这类载荷整条按「受保护」处理：快照与队列都是明文 JSON 落盘，密码字段一旦
 * 写进去就等于把口令留在本机，比正文泄露更糟。
 */
export function hasAccessPasswordField(value, depth = 0) {
  if (!value || typeof value !== "object" || depth > 6) return false;
  if (Array.isArray(value)) {
    return value.some((entry) => hasAccessPasswordField(entry, depth + 1));
  }
  for (const field of ACCESS_PASSWORD_FIELDS) {
    const raw = value[field];
    if (typeof raw === "string" && raw.trim()) return true;
  }
  return Object.values(value).some((entry) => hasAccessPasswordField(entry, depth + 1));
}

/**
 * 一份响应数据是否包含密码保护/加密内容。
 *
 * 列表项与嵌套字段里只要有一处标记受保护，整份数据就判定为受保护：快照与
 * 缓存都是整份写入，宁可少缓存一份数据，也不能把受保护内容留在本机。
 * 「逐资源判」是硬要求（§7.1）——列表响应的首层通常没有 visibility，
 * 只判首层等于整份放行。
 * 与 public/sw.js 的同名判定保持一致（SW 是独立脚本，无法 import）。
 */
export function isProtectedContentPayload(value, depth = 0) {
  if (!value || typeof value !== "object" || depth > 6) return false;
  if (Array.isArray(value)) {
    return value.some((entry) => isProtectedContentPayload(entry, depth + 1));
  }
  if (value.requires_password === true || value.is_encrypted === true) return true;
  if (isProtectedVisibilityValue(value.visibility)) return true;
  if (hasAccessPasswordField(value, depth)) return true;
  return Object.values(value).some((entry) => isProtectedContentPayload(entry, depth + 1));
}

// ---- 「应用确认公开」的资源登记（供 api.js 给 /uploads/ URL 打缓存标记）----
//
// 图片缓存不能依赖请求头（见上），所以改由应用主动登记：只有从**已经拿到
// 的响应数据**里读到 visibility === "public" 且不需要密码的文章/相册，其中
// 引用的 /uploads/ 路径才进登记表。api.js 只给登记过的 URL 追加缓存标记，
// sw.js 见到标记才落盘，其余一律不缓存。登记表是纯内存的，页面刷新即失效，
// 宁可少缓存也不猜测可见性。

const publicAssetPaths = new Set();
// 从字符串里抠出 /uploads/ 资源路径：Markdown/HTML/JSON 文本里都可能提到它，
// 遇到引号、括号、空白、查询串等分隔符即止。
const UPLOAD_PATH_PATTERN = /\/uploads\/[^"'()\s<>?#,;&=\\]*/g;

function collectUploadPaths(value, out = [], depth = 0) {
  if (depth > 6 || value == null) return out;
  if (typeof value === "string") {
    for (const match of value.matchAll(UPLOAD_PATH_PATTERN)) out.push(match[0]);
    return out;
  }
  if (Array.isArray(value)) {
    for (const entry of value) collectUploadPaths(entry, out, depth + 1);
    return out;
  }
  if (typeof value === "object") {
    for (const entry of Object.values(value)) collectUploadPaths(entry, out, depth + 1);
  }
  return out;
}

/** 递归收集响应里所有「自带 visibility 的资源对象」，用于逐资源判定（§7.1）。 */
function collectVisibilityNodes(value, out = [], depth = 0) {
  if (!value || typeof value !== "object" || depth > 6) return out;
  if (Array.isArray(value)) {
    for (const entry of value) collectVisibilityNodes(entry, out, depth + 1);
    return out;
  }
  if (typeof value.visibility === "string") out.push(value);
  for (const entry of Object.values(value)) collectVisibilityNodes(entry, out, depth + 1);
  return out;
}

// ---- 受保护资源的标识（§7.1 的跨快照清理）----
//
// 一篇文章改成密码保护后，它的明文摘要不止躺在 `article:<aid>` 那一份详情快照里：
// 文章列表、时光轴、仪表盘的 latest_articles 都带着同一条 `aid` 和 excerpt。只删详情
// 键等于列表快照仍然离线可读，"改动即刻生效"的隐私承诺从列表这条路漏出去。
// 因此判定为受保护时，按载荷里出现的**资源标识**把本账号作用域内所有提到它们的快照
// 一起删掉；一个标识都认不出来时（整份载荷被判受保护却没有可比对的 id），退化成清掉
// 本作用域的全部快照——宁可用户重新联网拉一次，也不留一份"可能含它"的副本。
const RESOURCE_ID_FIELDS = ["aid", "alb_id", "mid", "eid", "cid", "pid", "jid"];

function collectResourceIds(value, out = new Set(), depth = 0) {
  if (depth > 6 || value == null || typeof value !== "object") return out;
  if (Array.isArray(value)) {
    for (const entry of value) collectResourceIds(entry, out, depth + 1);
    return out;
  }
  for (const [field, inner] of Object.entries(value)) {
    if (RESOURCE_ID_FIELDS.includes(field)) {
      if (typeof inner === "string" || typeof inner === "number") {
        const text = String(inner).trim();
        if (text) out.add(text);
      }
      continue; // 标识字段本身是字符串，不再往里递归
    }
    collectResourceIds(inner, out, depth + 1);
  }
  return out;
}

function payloadReferencesIds(value, ids, depth = 0) {
  if (depth > 6 || value == null || typeof value !== "object") return false;
  if (Array.isArray(value)) return value.some((entry) => payloadReferencesIds(entry, ids, depth + 1));
  for (const [field, inner] of Object.entries(value)) {
    if (RESOURCE_ID_FIELDS.includes(field) && ids.has(String(inner).trim())) return true;
    if (payloadReferencesIds(inner, ids, depth + 1)) return true;
  }
  return false;
}

/**
 * 删掉本账号作用域里提到这些资源标识的快照，返回被清理用到的标识列表。
 *
 * 只在「载荷已判为受保护」时调用，所以宁可多删。作用域过滤是必要的：A 的密级变更
 * 不该顺手删掉 B 的公开快照（那会把别人的离线可用性弄没，也超出这次判定的授权）。
 */
async function purgeSnapshotsReferencing(payload) {
  const ids = collectResourceIds(payload);
  const store = await offlineStore("snapshots");
  if (!store) return [...ids];
  const prefix = snapshotScope();
  try {
    const records = (await store.getAll()) || [];
    const doomed = records.filter((record) => {
      if (!record || typeof record.key !== "string" || !record.key.startsWith(prefix)) return false;
      return ids.size === 0 ? true : payloadReferencesIds(record.payload, ids);
    });
    await Promise.all(doomed.map((record) => store.delete(record.key)));
  } catch {
    // 尽力而为：删不动也不能把受保护载荷写回去（调用方照样返回 false）。
  }
  return [...ids];
}

/** 把一条资源路径规整成登记表用的形式（去掉查询串/哈希，保证绝对路径）。 */
function toRegistryPath(value) {
  const raw = String(value || "").trim();
  if (!raw) return "";
  let pathname = raw;
  if (/^https?:\/\//i.test(raw)) {
    try {
      pathname = new URL(raw).pathname;
    } catch {
      return "";
    }
  } else {
    pathname = raw.split(/[?#]/)[0];
  }
  return /^\/uploads(?:\/|$)/i.test(pathname) ? pathname : "";
}

/** 登记一批「已确认可公开访问」的资源路径。 */
export function markPublicAssetPaths(values) {
  for (const raw of values || []) {
    const pathname = toRegistryPath(raw);
    if (pathname) publicAssetPaths.add(pathname);
  }
}

/**
 * 从一次文章/相册响应里登记其公开资源。
 *
 * **逐资源判，不判响应首层**（§7.1）：递归找出所有自带 `visibility` 的对象，
 * 每个独立判定——列表响应的首层没有可见性字段，按首层判等于整份放行；
 * 反过来，混合列表里那些确实公开的图片也不该被邻居连坐。
 * 只有归一化后**确实是 public**、且不带密码/加密标记的资源才登记，
 * 未知取值一律不登记（默认拒绝）。
 */
export function markPublicContent(payload) {
  for (const node of collectVisibilityNodes(payload)) {
    if (normalizeVisibility(node.visibility) !== "public") continue;
    if (node.requires_password === true || node.is_encrypted === true) continue;
    markPublicAssetPaths(collectUploadPaths(node));
  }
}

/** 该 /uploads/ 路径是否已被应用确认为公开资源。 */
export function isPublicAssetPath(path = "") {
  const pathname = toRegistryPath(path);
  return pathname ? publicAssetPaths.has(pathname) : false;
}

/** 清空登记（测试与账号切换时用；缓存侧由 SW 的 LOVE_CLEAR_OFFLINE_CACHE 兜底）。 */
export function clearPublicAssetMarks() {
  publicAssetPaths.clear();
}

/**
 * 判定变更后请 SW 清掉本机可能存过的媒体副本与运行时 JSON 副本，并丢弃登记表。
 *
 * 一篇内容从公开改成密码保护后，SW 只看得到那份**已隐去配图地址**的受保护响应，
 * 靠载荷里的引用删不干净它当年缓存过的那批图。整批清媒体是可接受的代价：触发点
 * 必然在线（刚拿到一次响应），损失只是重新拉图。清完还立一道短栅栏，挡住仍在途的
 * 图片响应把副本写回来（sw.js 的 LOVE_PURGE_MEDIA_CACHE）。
 *
 * `ids` 是这次判定涉及的资源标识（`purgeSnapshotsReferencing()` 抠出来的那一批）：
 * SW 的运行时缓存按 URL 索引，列表响应里那条摘要跟详情响应是两份独立副本，只删详情
 * URL 会留下列表那份。带上标识后 SW 会把正文提到它们的 JSON 条目一起删掉。
 *
 * 与 stores/auth.js 的登出清库同样只走 best-effort：worker 没接管时用注册表的
 * active worker，都拿不到就放弃（IndexedDB 侧的删除不受影响）。
 */
export function purgeCachedPublicMedia(ids = []) {
  const paths = [...publicAssetPaths];
  clearPublicAssetMarks();
  if (typeof navigator === "undefined" || !navigator.serviceWorker) return;
  const message = { type: "LOVE_PURGE_MEDIA_CACHE", paths, ids };
  if (navigator.serviceWorker.controller) {
    navigator.serviceWorker.controller.postMessage(message);
    return;
  }
  Promise.resolve(navigator.serviceWorker.getRegistration?.())
    .then((registration) => registration?.active?.postMessage(message))
    .catch(() => {});
}

// ---- 快照键的账号作用域（§4.2）----
//
// 快照是视图**直接读取**的本地数据，不经过 SW 的 URL 缓存键，所以 `love_uid`
// 加在 SW 那边隔离不到这里。A 留下私有列表的快照后换账号，B 离线打开同一视图
// 就会读到 A 的内容。键统一拼账号段，记录里再存一份 ownerUid 双重校验：
//
//   uid:<love_uid>:timeline:page:1   已登录（/me 成功后 love_uid 落盘）
//   anon:timeline:page:1             未登录：这类响应本来就只有匿名可见的内容
//
// 两个作用域互不读取。登出会 wipeOfflineData() 清库，换账号（不登出）时
// love_uid 立刻换值，旧账号的快照对新账号不可见。

function snapshotScope() {
  const uid = currentAccountUid();
  return uid ? `${UID_SEGMENT}${uid}:` : "anon:";
}

function scopedKey(key) {
  return `${snapshotScope()}${key}`;
}

const SCOPED_PREFIXES = [UID_SEGMENT, "anon:"];

// 旧版本（键不带作用域）残留的快照：不迁移、不认领，见到就删。把 `articles`
// 迁进某个账号，等于把上一个人在未登录状态读到的内容算成这个人自己的快照。
let legacySnapshotSwept = false;

/** 仅测试用：让清理标记回到"本次会话还没扫过"。 */
export function resetSnapshotSweepForTests() {
  legacySnapshotSwept = false;
}

async function sweepLegacySnapshots() {
  if (legacySnapshotSwept) return;
  legacySnapshotSwept = true;
  try {
    // 两个独立事务：idb 的自动提交事务在 await 之后可能已经关闭，先 getAllKeys
    // 再 delete 会撞上 TransactionInactiveError。
    const read = await offlineStore("snapshots", "readonly");
    if (!read) return;
    const keys = (await read.getAllKeys()) || [];
    const stale = keys.filter(
      (key) => typeof key === "string" && !SCOPED_PREFIXES.some((prefix) => key.startsWith(prefix)),
    );
    if (!stale.length) return;
    const write = await offlineStore("snapshots");
    if (!write) return;
    await Promise.all(stale.map((key) => write.delete(key)));
  } catch {
    legacySnapshotSwept = false;
  }
}

/**
 * 密级变更的「封口」时刻（§7.1）。
 *
 * 拒写只判**载荷自身**是不够的：一份公开响应在飞行途中，用户把文章改成密码保护，
 * 那次受保护响应先到并把同 key 快照删掉，随后旧响应落地——它自己带的还是改动前的
 * 公开载荷，密级检查放行，明文又被写回本机。这纯粹是**提交顺序**问题，只能靠"这份
 * 数据是什么时候的请求"来判。
 *
 * 所以本机每次识别到受保护内容就把封口时刻推进到现在：只有**在封口之后发出**的请求
 * 才允许写快照。用时刻而不是代次计数器，是因为视图侧本来就能在 fetch 前取一个
 * `Date.now()`，无须额外协调。
 *
 * 封口只在 `SEAL_WINDOW_MS` 内有效：它要挡的是当时仍在途的那批请求（axios 超时远短
 * 于此），过期后继续封口只会让快照永久失效、离线可浏览性白白退化。
 */
const SEAL_WINDOW_MS = 5 * 60 * 1000;
let protectionSealedAt = 0;

function sealProtectionChange() {
  protectionSealedAt = Date.now();
}

/** 这份写入是否晚于最近一次密级变更。`issuedAt` 为 0 表示发出时刻未知 → 拒写。 */
function writeAllowedAfterSeal(issuedAt) {
  if (!protectionSealedAt) return true;
  if (Date.now() - protectionSealedAt > SEAL_WINDOW_MS) return true;
  return Number(issuedAt) > protectionSealedAt;
}

/** 仅测试用：清掉封口状态。 */
export function resetSnapshotSealForTests() {
  protectionSealedAt = 0;
}

/**
 * 保存一份快照。返回是否成功（存储不可用/被禁用时 false，调用方忽略）。
 *
 * 受保护内容拒写，并顺手删掉同一 key 的旧快照**以及本账号作用域里任何提到这些资源
 * 标识的快照**——文章改成密码保护后，本机之前存的明文副本不能继续留在离线库里，
 * 而列表快照/仪表盘快照里的摘要与详情快照是两份独立数据（§7.1）。
 *
 * `issuedAt` 是**这份响应对应的请求发出的时刻**（调用方在 fetch 前记下的
 * `Date.now()`）。没有它就无法判断"这条写入是新是老"（§7.1 的封口规则）：不传按
 * "发出时刻未知"处理，一旦本机刚发生过密级变更就被拒写——宁可这次不落盘，也不能让
 * 密级变更之前发出的那份明文响应把快照写回来。
 */
export async function saveSnapshot(key, payload, { issuedAt = 0 } = {}) {
  if (!key || payload === undefined) return false;
  // 先清旧键再开写入事务：同一 store 上叠两个读写事务只会有一个是白等。
  await sweepLegacySnapshots();
  const store = await offlineStore("snapshots");
  if (!store) return false;
  const scoped = scopedKey(key);
  if (isProtectedContentPayload(payload)) {
    // 拒写 + 删本机旧快照 + 清掉**任何提到这些资源**的快照（列表/仪表盘里的摘要同样是
    // 明文副本）+ 请 SW 清掉它当年缓存过的公开配图与运行时 JSON 列表（§7.1）。
    const ids = await purgeSnapshotsReferencing(payload);
    await deleteSnapshot(key);
    purgeCachedPublicMedia(ids);
    sealProtectionChange();
    return false;
  }
  if (!writeAllowedAfterSeal(issuedAt)) return false;
  try {
    await store.put({ key: scoped, ownerUid: currentAccountUid(), payload, fetchedAt: Date.now() });
    return true;
  } catch {
    return false;
  }
}

/**
 * 读取最近一份快照；超过保留期视为不存在。无快照时返回 null。
 */
export async function loadSnapshot(key) {
  if (!key) return null;
  const store = await offlineStore("snapshots", "readonly");
  if (!store) return null;
  try {
    const record = await store.get(scopedKey(key));
    if (!record) return null;
    // 作用域内还要求 ownerUid 同源：手改/迁移异常的记录一律视为无快照。
    if (record.ownerUid !== undefined && record.ownerUid !== currentAccountUid()) return null;
    if (Date.now() - record.fetchedAt > MAX_AGE_MS) return null;
    return { payload: record.payload, fetchedAt: record.fetchedAt };
  } catch {
    return null;
  }
}

export async function deleteSnapshot(key) {
  if (!key) return;
  const store = await offlineStore("snapshots");
  if (!store) return;
  try {
    await store.delete(scopedKey(key));
  } catch {
    // 清理失败不影响主流程。
  }
}
