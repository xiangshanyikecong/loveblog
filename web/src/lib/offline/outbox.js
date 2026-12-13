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

// 离线写入队列（outbox）——重放引擎（设计见 docs/design/WEB_OFFLINE_WEAK_NETWORK_DESIGN.md §6）。
//
// 职责：
// - 暂存断网期间失败的写操作（JSON 载荷，白名单见 QUEUEABLE）；
// - 恢复联网后按序重放：同一资源串行、跨资源并发 1（v1 串行，简单可靠）；
// - 幂等：创建类请求在发出前就带上 Idempotency-Key（api.js 请求拦截器），
//   重放复用同一个 key，服务端返回首次创建的资源，绝不重复；
// - 409 冲突（article.update 的 If-Match 过期）：先 GET 判断服务端内容是否
//   已经等于待写内容（首次请求其实已生效）——相等直接完成，不等才标记冲突
//   交由用户裁决；401 暂停整个队列等待重新登录；其余 4xx 直接死信；
// - 网络类失败按 1s/5s/15s/30s/60s/120s 退避重试，超过 8 次转死信。
//
// 隐私边界：队列只存 JSON 载荷，不存 FormData/媒体；密码保护内容的写入
// 不入队。判定不看请求头（作者/伴侣保存受保护文章时并不带
// X-Content-Password），而是看载荷本身是否声明受保护或携带访问密码；载荷
// 压根没写密级时（加密状态只存在于服务端文章行上）由调用方绑定的
// `__outboxProtected` 兜底——未声明一律拒写，见 PROTECTION_MUST_BE_BOUND。

import { computed, ref } from "vue";
import { bindDraftToServerAid, resolveDraftServerBinding } from "./drafts";
import { offlineStore, updateRecord } from "./db";
import { isProtectedContentPayload, normalizeVisibility } from "./snapshots";

export const OUTBOX_MAX_ATTEMPTS = 8;
const BACKOFF_MS = [1000, 5000, 15000, 30000, 60000, 120000];

// 跨标签页派发租约（设计文档 §6.2）。队列存在 IndexedDB 里，同一浏览器的每个标签
// 页都有一份 `outbox.js` 在监听 online/轮询并派发，同一条 pending 项可能被两个标签
// 页同时取出：先发的那条推进版本、删掉记录，后发的那条撞一个根本不存在于用户心智
// 里的 409，还被判成"外部编辑"冻住整条队列。所以发送前先**认领**，认领带时间戳的
// 租约，派发结束即释放。
const CLAIM_TTL_MS = 90_000; // 超过此时长视为持有者已崩溃，租约自然失效
function newTabId() {
  // sessionStorage：同一标签页刷新后仍是同一个身份（旧租约能被自己回收），
  // 不同标签页各得一个（这正是需要区分的粒度）。
  const key = "love:outbox:tab-id";
  try {
    const existing = globalThis.sessionStorage?.getItem(key);
    if (existing) return existing;
    const created =
      globalThis.crypto?.randomUUID?.() ?? `tab-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
    globalThis.sessionStorage?.setItem(key, created);
    return created;
  } catch {
    // 无痕/存储不可用：退回内存身份，本标签页内仍然唯一。
    return `tab-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
  }
}
const TAB_ID = newTabId();

/** 这条记录是否正被**别的**标签页持有且租约未过期。 */
function claimedByOther(item, now = Date.now()) {
  return Boolean(
    item?.claimedBy && item.claimedBy !== TAB_ID && now - (item.claimedAt || 0) < CLAIM_TTL_MS,
  );
}

/**
 * 可离线入队的写操作白名单。`needsKey` 的创建类请求会在发出前被
 * api.js 请求拦截器附加 Idempotency-Key（重放复用）。
 */
export const QUEUEABLE = [
  { kind: "article.create", method: "POST", pattern: /^\/v1\/articles$/, needsKey: true },
  { kind: "article.update", method: ["PUT", "PATCH"], pattern: /^\/v1\/articles\/[^/]+$/, needsKey: false },
  { kind: "article.delete", method: "DELETE", pattern: /^\/v1\/articles\/[^/]+$/, needsKey: false },
  { kind: "moment.create", method: "POST", pattern: /^\/v1\/timeline$/, needsKey: true },
  { kind: "moment.delete", method: "DELETE", pattern: /^\/v1\/timeline\/[^/]+$/, needsKey: false },
  { kind: "moment.comment", method: "POST", pattern: /^\/v1\/timeline\/[^/]+\/comments$/, needsKey: true },
  { kind: "checkin.create", method: "POST", pattern: /^\/v1\/checkins$/, needsKey: true },
];

/**
 * 必须由调用方绑定密级才允许入队的**正文类**写入（§2.1 / §6.4）。
 *
 * 判定依据是「这份载荷会不会把可读正文留在本机」。`article.delete` 不在此列：它没有
 * 正文，队列里那条 DELETE 重放失败也不会泄露任何内容，把它挡住只会让用户的删除操作
 * 凭空丢失。
 */
const PROTECTION_MUST_BE_BOUND = new Set(["article.create", "article.update"]);

export function matchQueueable(method, url) {
  if (!method || !url) return null;
  const upper = String(method).toUpperCase();
  const path = String(url).split("?")[0];
  return (
    QUEUEABLE.find(
      (entry) =>
        (Array.isArray(entry.method) ? entry.method.includes(upper) : entry.method === upper) &&
        entry.pattern.test(path),
    ) || null
  );
}

export class OutboxQueuedError extends Error {
  constructor(kind, item) {
    super("queued-offline");
    this.name = "OutboxQueuedError";
    this.kind = kind;
    this.item = item;
  }
}

// ---- 响应式状态（模块级单例，与 stores/auth.js 同一模式） ----

/**
 * 队列归属账号。
 *
 * 与聊天草稿用的 `love_uid` 分开存：草稿在重载失败（离线/5xx）时必须保住
 * 原账号的 key，而队列在换账号时必须立刻失效——两个需求的时机相反，共用
 * 一个 key 会让其中一边出错。
 */
function currentUid() {
  try {
    return globalThis.localStorage?.getItem("love_outbox_uid") || null;
  } catch {
    return null;
  }
}

/**
 * 请求发出时抄一份身份（api.js 请求拦截器调用）。
 *
 * 失败落回错误拦截器可能晚于换账号：A 发出请求 → 登录页切到 B（`love_outbox_uid`
 * 被换掉）→ A 的请求这时才失败。入队时现读会把 A 的正文记到 B 名下，联网后用 B
 * 的会话提交出去。所以身份跟着**那次请求**走，入队只认发出时抄下的值。
 */
export function captureRequestOwner() {
  return currentUid();
}

const pendingCount = ref(0);
const flushing = ref(false);
const authPaused = ref(false);
const lastQueueEmptyAt = ref(null);
// 被"未解决的冲突/死信"冻住的资源条数（§6.2）：横幅用它解释"为什么队列不动了"，
// 否则冻结在用户眼里就等于卡死。
const blockedResources = ref(0);

export const outboxState = {
  pendingCount,
  flushing,
  authPaused,
  lastQueueEmptyAt,
  blockedResources,
};

export function useOutbox() {
  return {
    pendingCount,
    flushing,
    authPaused,
    lastQueueEmptyAt,
    blockedResources,
    isOnline,
  };
}

export const isOnline = ref(typeof navigator === "undefined" ? true : navigator.onLine !== false);

if (typeof window !== "undefined") {
  window.addEventListener("online", () => {
    isOnline.value = true;
    clearBackoffs();
    flushOutbox();
  });
  window.addEventListener("offline", () => {
    isOnline.value = false;
  });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") flushOutbox();
  });
  // 在线时的轻量轮询：覆盖错过的 online 事件（如休眠唤醒）。
  setInterval(() => {
    if (isOnline.value) flushOutbox();
  }, 15000);
}

// ---- 存取 ----

async function store() {
  return offlineStore("outbox");
}

/**
 * 待同步条数。
 *
 * 用 `status` 索引 `count("pending")` 会把**别的账号**的 pending 项也数进来：横幅于是
 * 显示"3 项待同步"，面板里却一条都没有（派发与列表都按归属过滤过），用户对着一个动不
 * 起来的数字。队列本就几十条以内，改成读全表再按归属数。
 */
export async function countPending() {
  const items = await listOutboxItems({ ownOnly: true });
  return items.filter((item) => item.status === "pending").length;
}

/**
 * 被冻结的资源条数：某资源的队首是 `conflict` 或 `dead` 时，该资源后面的写操作
 * 一律不派发（§6.2）。横幅/面板用它告诉用户"这篇为什么还在等着"，而不是让人
 * 以为同步卡死了。
 */
export async function countBlockedResources() {
  const items = await listOutboxItems({ ownOnly: true });
  const keys = new Set();
  for (const item of items) {
    if (item.status !== "conflict" && item.status !== "dead") continue;
    keys.add(item.resourceKey || item.url || item.kind);
  }
  return keys.size;
}

/** 认领的租约用完就放掉；记录已被删除/属于别人时什么都不写。 */
async function releaseClaim(id) {
  await updateRecord("outbox", id, (record) => {
    if (!record || record.claimedBy !== TAB_ID) return false;
    return { ...record, claimedBy: null, claimedAt: 0 };
  });
}

async function refreshCounts() {
  pendingCount.value = await countPending();
  blockedResources.value = await countBlockedResources();
}

/**
 * 列出队列项。
 *
 * `ownOnly` 给界面用：队列在 401 后会保留，换账号登录到 `/me` 认出身份变化之间有一
 * 小段窗口，此时把上一个账号的项列进面板（面板还能"复制内容"）等于把别人的正文摊给
 * 现在的人看。内部与测试仍用默认的"整库视图"——派发前的归属校验本来就要看到全部记录
 * 才能判断"这条不是我的"。
 */
export async function listOutboxItems({ ownOnly = false } = {}) {
  const s = await store();
  if (!s) return [];
  const items = await s.getAll();
  if (!ownOnly) return items;
  const uid = currentUid();
  return items.filter((item) => belongsToCurrentAccount(item, uid));
}

/**
 * 同一资源的分组键（设计文档 §4.2 / §6.2）。
 *
 * 派发要"先看队首"，队首按资源算：`article.create` 与它后续的 update 必须
 * 落在同一组里，否则创建还没成功就把更新发出去。创建类的服务端 id 此刻还不
 * 存在，用本地创作句柄（`localId`）归组；一旦解析出服务端 id（重放成功或幂等
 * 冲突返回既有资源），组键跟着换成 `article:<aid>`。
 *
 * **拿不到句柄的创建类返回 null**：调用方据此拒绝入队。曾经的做法是退化成共享
 * 的 `article:local:unknown`，两篇都没有句柄的新建会落进同一组——第一篇创建成功
 * 后，第二篇的后续写操作会按这一组被改写到第一篇身上（等于把 B 写的正文覆盖到 A
 * 的文章）。宁可直接失败让用户重发，也不能猜是哪一篇。
 */
export function resourceKeyOf(kind, config) {
  const path = String(config?.url || "").split("?")[0].split("#")[0];
  const localId = config?.__outboxLocalId ? String(config.__outboxLocalId) : null;
  const article = path.match(/^\/v1\/articles(?:\/([^/?]+))?$/);
  if (article) {
    const aid = article[1];
    if (aid && aid !== "new") return `article:${aid}`;
    if (!localId) return null;
    // drafts.js 分配的句柄自带 `local:` 前缀（`local:<uuid>`），不要叠成
    // `article:local:local:…`；旧调用方传的裸 "new" 保持原键，历史队列项不搬家。
    return localId.startsWith("local:") ? `article:${localId}` : `article:local:${localId}`;
  }
  const moment = path.match(/^\/v1\/timeline(?:\/([^/?]+))?/);
  if (moment) {
    const mid = moment[1];
    // 没有 mid 的创建类：用幂等键区分"哪一次创作"，不同创作之间不该互斥。
    return mid ? `moment:${mid}` : `moment:new:${config?.__outboxKey ?? "anon"}`;
  }
  if (/^\/v1\/checkins/.test(path)) return `checkin:new:${config?.__outboxKey ?? "anon"}`;
  return path;
}

async function nextDispatchable(skipKeys = null) {
  const s = await store();
  if (!s) return null;
  const items = await s.getAll();
  // 归属账号必须在**读完队列之后**才取：`store()`/`getAll()` 都是异步的，
  // 等待期间换账号登录（LoginView.completeLogin 会清掉这个 key）会让先取到
  // 的旧 uid 把上一个账号的项选出来。
  const uid = currentUid();
  const owned = items.filter((item) => belongsToCurrentAccount(item, uid));
  // ① 先按账号过滤，再按资源定队首。反过来（先全局取队首再验归属）会让
  //    A 的同资源旧项挡住 B：A 的项 id 更小 → 成为队首 → 归属校验不通过 →
  //    直接跳过整条派发，B 自己的项永远排不上。
  const pending = owned.filter((item) => item.status === "pending");
  pending.sort((a, b) => a.id - b.id);
  // 该资源是否已被一个**未解决**的队首冻结（§6.2）：冻结前同资源后面的操作一律不发。
  // - `conflict`：等用户裁决，裁决前若让后面的删除先跑，用户还没看过冲突文章就没了。
  // - `dead`：死信代表"这一次写没生效"。越过它就是把后来的内容盖在一段从未落库的
  //   改动之上，而用户以为两条都同步了——同资源严格串行要的正是这件事。死信在队列
  //   面板里可见并可"重试/丢弃"（§6.5），任一操作都会解除冻结；`blockedResources`
  //   让横幅能说清"为什么不动了"，不会变成看不见的卡死。
  const frozen = new Set(
    owned
      .filter((item) => item.status === "conflict" || item.status === "dead")
      .map((item) => item.resourceKey || item.url || item.kind),
  );
  // ② 两步走：每个资源先定队首（`id` 最小的 pending 项）；只在"队首自己
  //    到点"的队首里挑。缺了第一步，第一条退避时第二条会被越过先发出去，既破坏
  //    同资源顺序，也会让第一条之后重试时撞上第二条推进过的版本。
  const heads = new Map();
  for (const item of pending) {
    const key = item.resourceKey || item.url || item.kind;
    if (frozen.has(key)) continue;
    // 本轮已经抢输过一次的资源：不再重选，否则会在同一个队首上原地打转。
    if (skipKeys?.has(key)) continue;
    // 别的标签页正持有这条的派发租约：整个资源本轮跳过（不能越过队首发第二条）。
    if (claimedByOther(item)) continue;
    if (!heads.has(key)) heads.set(key, item);
  }
  const now = Date.now();
  let best = null;
  for (const head of heads.values()) {
    if ((head.nextAttemptAt || 0) > now) continue;
    if (!best || head.id < best.id) best = head;
  }
  return best;
}

/**
 * 选出队首并**在同一事务里**把它认领给本标签页（§6.2 跨标签页互斥）。
 *
 * 只做"读出来再写认领"是不夠的：`offlineStore()` 每次调用开一个事务，两个标签页
 * 完全可以都先读到"没人在用"，然后同一条队列项发出去两次——先发的那条推进版本，
 * 后发的那条撞出一个用户从没制造过的 409。所以认领走 `updateRecord()` 的
 * 读—改—写单事务：读到别人没过期就返回 `false` 不写，谁写进去谁发。
 * 认领失败时返回 null 并把该资源让给下一个候选（不同资源之间不受影响）。
 */
async function claimNextDispatchable(skipKeys) {
  for (let guard = 0; guard < 32; guard += 1) {
    const head = await nextDispatchable(skipKeys);
    if (!head) return null;
    const key = head.resourceKey || head.url || head.kind;
    const claimed = await updateRecord("outbox", head.id, (record) => {
      if (!record || record.status !== "pending") return false;
      if (claimedByOther(record)) return false;
      return { ...record, claimedBy: TAB_ID, claimedAt: Date.now() };
    });
    if (claimed.ok && claimed.record) return claimed.record;
    // 抢输了（别的标签页刚把这条认领走）。整个资源让给下一轮派发——**不能**退回去发
    // 同资源的第二条，那正是 §6.2 第一步要防的"越过队首"。
    skipKeys.add(key);
  }
  return null;
}

/**
 * 队列项是否属于当前登录账号。
 *
 * 队列在 401 暂停后会保留，而登录页允许不登出直接换账号。若不校验，
 * A 遗留的正文会用 B 的会话提交，服务端记在 B 名下。
 *
 * 没有 ownerUid 的记录（升级前写入的旧数据）在任何情况下都不派发：既不能
 * 当作"匿名"放行（那等于跳过校验），也不能认领给当前账号（无法证明归属）。
 * 它们会留在队列里由用户手动处理，或随登出清库消失。
 */
function belongsToCurrentAccount(item, uid) {
  // 无归属记录一律不派发。`uid == null` 时放行等于把"身份未知"当成"匿名"：
  // 换账号登录会把 love_outbox_uid 清成 null（LoginView.completeLogin），
  // 那一刻这些旧记录就会用新会话被发出去。入队与认领都早已拒绝无 uid 的
  // 写入，这里关掉最后一个出口。
  if (item.ownerUid == null) return false;
  if (uid == null) return false; // 身份尚未验证（未登录 / /me 失败）：一律不发
  return item.ownerUid === uid;
}

async function clearBackoffs() {
  const s = await store();
  if (!s) return;
  const uid = currentUid();
  const items = (await s.getAll()).filter(
    (item) => item.status === "pending" && belongsToCurrentAccount(item, uid),
  );
  for (const item of items) {
    if (item.nextAttemptAt && item.nextAttemptAt > Date.now()) {
      await s.put({ ...item, nextAttemptAt: 0 });
    }
  }
}

let retryTimer = null;

function scheduleRetry() {
  if (retryTimer) clearTimeout(retryTimer);
  retryTimer = setTimeout(() => {
    retryTimer = null;
    flushOutbox();
  }, 2000);
}

// ---- 入队（由 api.js 拦截器调用） ----

/**
 * 载荷是否声明了密码保护（或直接携带访问密码）。
 *
 * 判定只看**数据本身**，不看请求头：作者与伴侣保存自己的受保护内容时前端
 * 根本不带 X-Content-Password，靠头判定等于没判。访问密码一旦进 IndexedDB
 * 就是明文躺在本机（见 drafts.js「访问密码字段永不落盘」），所以这类写入
 * 整条拒绝入队，联网后由用户重发。
 */
function payloadMarksProtectedContent(data) {
  let body = data;
  if (typeof body === "string") {
    try {
      body = JSON.parse(body);
    } catch {
      return false;
    }
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) return false;
  if (typeof body.password === "string" && body.password.trim()) return true;
  return isProtectedContentPayload(body);
}

export async function enqueueFailedRequest(kind, config) {
  const s = await store();
  if (!s) return null;
  // FormData/二进制载荷不入队（v1 只支持 JSON 载荷，见设计文档 §6.4）。
  if (typeof FormData !== "undefined" && config.data instanceof FormData) return null;
  const headers = config.headers || {};
  if (headers["X-Content-Password"] || headers["x-content-password"]) return null;
  if (payloadMarksProtectedContent(config.data)) return null;
  // **载荷里没有密级字段 ≠ 内容不敏感**（§2.1）。编辑器的保存载荷只带 `visibility`，
  // 服务端文章上的 `is_encrypted` 不在其中：一篇「加密 + visibility=private」的文章
  // 会被上面的载荷判成可入队，正文（本就是解密后的明文）随后就躺在 IndexedDB 里了。
  // 所以正文类写入必须由调用方**显式绑定**当前编辑态的密级（api.js 的 `protection`
  // 选项 → `__outboxProtected`），与草稿的密级规则同一套判据：
  // - `false`：已确认公开、未加密、不带访问密码 → 允许入队；
  // - `true`：受保护 → 拒绝，联网后由用户重发；
  // - 缺省（调用方没声明）：状态未知，同样拒绝——宁可丢一次离线保存，也不能把
  //   不明密级的正文留在本机。删除类不带正文，不受此规则约束。
  if (PROTECTION_MUST_BE_BOUND.has(kind.kind) && config.__outboxProtected !== false) return null;

  // 归属账号取**请求发出时**抄下的 uid（api.js 拦截器写入 __outboxUid）。
  // 没有确定归属的写入一律不入队：这类记录之后无法证明属于谁，若被当成匿名
  // 放行或事后认领给某个账号，都可能把上一个账号的内容用当前会话提交出去。
  // 现读当前 uid 是不安全的——失败落回这里时账号可能已经换过了（§4.2）。
  const ownerUid = config?.__outboxUid || null;
  if (!ownerUid) return null;

  // 资源键推导不出 = 这次离线创建没有唯一句柄（§4.2）。不入队，也不回退到共享组。
  const resourceKey = resourceKeyOf(kind, config);
  if (!resourceKey) return null;

  const record = {
    kind: kind.kind,
    method: String(config.method || "post").toUpperCase(),
    url: config.url,
    body: typeof config.data === "string" ? config.data : config.data == null ? null : JSON.stringify(config.data),
    contentType: headers["Content-Type"] || headers["content-type"] || "application/json",
    ifMatch: headers["If-Match"] || headers["if-match"] || null,
    idempotencyKey: config.__outboxKey || null,
    // 归属账号：队列可能在登出后保留（401 暂停），而登录页允许不登出直接
    // 换账号。重放时必须确认当前登录者就是当初写这条的人，否则 A 的正文
    // 会以 B 的身份提交。
    ownerUid,
    // 同资源串行重放的分组键（§4.2）；派发时先定每组的队首（§6.2）。
    resourceKey,
    // 入队时的 If-Match 是否来自可验证的服务端版本。false 的更新项在重放前
    // 必须先 GET 定版，绝不退化成无锁覆盖（§5.2）。
    baselineKnown:
      kind.kind !== "article.update" ||
      Boolean(headers["If-Match"] || headers["if-match"]),
    // 本次创作的本地句柄（编辑器路由作用域，如 "new"）。重放成功后服务端
    // 才给出真实 id，靠它把「本地草稿 → 服务端资源」对上，后续写操作才不会
    // 再 POST 一份副本。
    localId: config.__outboxLocalId ? String(config.__outboxLocalId) : null,
    createdAt: Date.now(),
    attempts: 0,
    nextAttemptAt: 0,
    lastError: null,
    status: "pending", // pending | conflict | dead
  };
  const id = await s.add(record);
  await refreshCounts();
  scheduleFlushSoon();
  return { ...record, id };
}

// 入队后稍作等待再试一次（网络往往瞬断，多数情况能立即重放成功）。
let flushSoonTimer = null;
function scheduleFlushSoon() {
  if (flushSoonTimer) return;
  flushSoonTimer = setTimeout(() => {
    flushSoonTimer = null;
    flushOutbox();
  }, 1000);
}

/**
 * 同资源是否还有未完成的操作（§6.2 的"在线直发也要排队"）。
 *
 * 在线写入原先绕过队列直接发：旧更新已经躺在队列里等重放、网络随后恢复时，用户
 * 新点的删除会先到达服务端，队列里那条旧更新随后重放就撞上"文章已删除"。同资源
 * 必须只有一个执行顺序，而队列是唯一能记住这个顺序的地方——所以队列里有未跑完的
 * 同资源项时，这条新操作也进队列排在它后面。其它资源的请求不受影响。
 *
 * `dead`（死信）**也算未完成**（§6.2 冻结规则）：死信代表那一次写没有落到服务端，
 * 让它后面的操作先走等于把同资源的顺序打乱——B 成功、A 的修改永久丢在本地，用户
 * 还以为都同步完了。冻结只针对**该资源**，其它资源照常派发；用户处理死信（重试或
 * 丢弃）即解除。横幅用 `blockedResources` 说明"有 N 个内容被冲突/死信挡住"，
 * 不会变成静默卡死。
 */
export async function hasUnfinishedForResource(config, ownerUid = null) {
  const kind = matchQueueable(config?.method, config?.url);
  if (!kind) return false;
  const key = resourceKeyOf(kind, config);
  if (!key) return false;
  const uid = ownerUid || currentUid();
  if (!uid) return false;
  const s = await store();
  if (!s) return false;
  const items = await s.getAll();
  return items.some(
    (item) =>
      item.ownerUid === uid &&
      (item.resourceKey || item.url || item.kind) === key &&
      (item.status === "pending" || item.status === "conflict" || item.status === "dead"),
  );
}

// ---- 重放 ----

let flushPromise = null;

export function flushOutbox() {
  if (flushPromise) return flushPromise;
  flushPromise = drain().finally(() => {
    flushPromise = null;
  });
  return flushPromise;
}

async function drain() {
  if (authPaused.value || !isOnline.value) return;
  flushing.value = true;
  // 本轮"队首被别的标签页抢走"的资源集合：只在一次 drain 内有效，下一轮重新看
  // （对方多半已经发完并释放租约了）。
  const skipKeys = new Set();
  try {
    for (;;) {
      if (authPaused.value || !isOnline.value) return;
      const item = await claimNextDispatchable(skipKeys);
      if (!item) {
        // "这一轮挑不出能发的"不等于"队列空了"：队首可能被冲突/死信冻住，也可能正被另一个
        // 标签页认领。只有当前账号确实没有 pending 项时才记"上次同步完成"，否则面板会显示
        // 一个刚刷新的时间，而实际上还有内容等着用户处理。
        if ((await countPending()) === 0) lastQueueEmptyAt.value = Date.now();
        return;
      }
      try {
        await dispatchClaimed(item);
      } finally {
        // 租约必须放：记录还在（退避/转冲突/转死信/401 暂停）时，别的应用了 TTL
        // 的等待都是白等；记录已删时 releaseClaim 自己什么都不写。
        await releaseClaim(item.id);
      }
    }
  } finally {
    flushing.value = false;
    await refreshCounts();
  }
}

/** 队首已被本标签页认领：跑完这一次派发的全部后续处理。 */
async function dispatchClaimed(item) {
  // 发送前按**当前**账号复验一次归属。选单与发出之间隔着 IndexedDB 的
  // await，换账号登录可能正好落在里面；复验把窗口收窄到"同一次同步代码
  // 之内"（发送本身的账号跳转竞态在 sender 那一跳，消不掉）。用 return
  // 而非 continue：换账号后旧账号的项本就选不到，15s 轮询会接手新账号。
  if (!belongsToCurrentAccount(item, currentUid())) return;
  const target = await retargetResolvedArticle(item);
  if (!target) return;
  // 没有可验证基准的更新不裸发（§5.2）：要么带得上 If-Match，要么转冲突
  // 让用户裁决，绝不退化成无锁覆盖——那会把伴侣在这段离线时间里的修改抹掉。
  const based = await requireBaseline(target);
  if (based !== "ok") return; // conflict（已转冲突）/ gone（记录已删）：换下一条
  try {
    const response = await replayItem(target);
    // 创建类重放成功：服务端返回的 aid 是这次本地创作第一次拿到的真实
    // id，记下来供编辑器与后续写操作使用，否则下次保存还会再建一篇。
    // 顺序是硬要求（§6.2 创建收尾）：**先**把「本地句柄 → 服务端 aid + version」
    // 连同草稿键搬家一起落盘，**再**删除创建项。反过来就会留下"创建项没了、
    // 映射还没写"的中间态，同句柄那些后续更新再也找不到目标文章。
    await bindResolvedArticle(target, response?.data);
    // 更新类成功推进了版本：把新版本转给同资源后面那些"基准可验证"的项，
    // 免得它们带着自己刚写掉的旧版本撞出一个假冲突（§6.2）。
    await advanceSameResourceBaselines(target, response?.data);
    await markDone(target);
  } catch (error) {
    const handled = await handleReplayFailure(target, error);
    if (handled === "auth") {
      authPaused.value = true;
      return;
    }
    if (handled === "retry") {
      scheduleRetry();
      return;
    }
    // "dead"/"conflict"/"done"：继续处理下一条。
  }
}

function defaultSend(config) {
  // 延迟 import 避免循环依赖：api.js 引入本模块做入队，重放时才需要 api。
  // 动态 import 在打包后依然是同一实例。
  return import("../api").then(({ api }) => api.request(config));
}

// 测试可通过 setOutboxSender 注入假发送器；生产环境保持 defaultSend。
let sender = defaultSend;

export function setOutboxSender(fn) {
  sender = fn;
}

export function replayItem(item, send = sender) {
  const headers = { "Content-Type": item.contentType || "application/json" };
  if (item.ifMatch) headers["If-Match"] = item.ifMatch;
  if (item.idempotencyKey) headers["Idempotency-Key"] = item.idempotencyKey;
  // 队列归属声明（§6.2）：服务端把它和当前会话账号比对。派发前的复验只覆盖
  // 本标签页，另一个标签页把共享 Cookie 换成 B 的会话时，客户端自己看不出来，
  // A 的正文会以 B 的身份入库。服务端比对不一致 → 403 outbox_owner_mismatch，
  // 队列保留该条并暂停，等 A 重新登录。
  if (item.ownerUid) headers["X-Offline-Owner"] = String(item.ownerUid);
  return send({
    method: item.method,
    url: item.url,
    data: item.body == null ? undefined : item.body,
    headers,
    __outboxSkip: true, // 重放失败不再自动入队（已在队列里）
    // 重放遇 401 只暂停队列等重新登录（handleReplayFailure 的 "auth" 分支），
    // 绝不能触发全局 401 处理——那会连带 wipeOfflineData 把队列和草稿一起清掉。
    skipAuthInvalidation: true,
  });
}

async function markDone(item) {
  const s = await store();
  if (!s) return;
  const fresh = await s.get(item.id);
  if (fresh) await s.delete(item.id);
  await refreshCounts();
}

/**
 * 把重放拿到的服务端 aid（连同样本版本号）与这次本地创作的句柄对上，顺带迁移
 * 草稿键。只有创建类、且入队时带了 localId 的记录才需要。
 *
 * 版本号一起记下来：这篇内容后续的更新要用它当 `If-Match`（§5.2），只存 aid
 * 会让"刚创建的文章"退化成无锁覆盖。
 */
async function bindResolvedArticle(item, data) {
  if (!item || item.kind !== "article.create" || !item.localId) return;
  const serverId = data?.aid || null;
  if (!serverId) return;
  const version = data?.__etag ?? data?.version ?? null;
  await bindDraftToServerAid(item.localId, serverId, version);
}

/**
 * 创建类队列项的本地句柄已经解析出服务端 id（上一次重放成功，或幂等冲突
 * 返回了既有资源）：这条还排着队的 POST 其实是在重复创建同一篇内容，改写
 * 成对既有文章的 PUT。改写结果落回队列，免得每轮派发重算一遍。
 */
async function retargetResolvedArticle(item) {
  if (item.kind !== "article.create" || !item.localId) return item;
  const binding = await resolveDraftServerBinding(item.localId);
  const serverId = binding?.serverAid ?? null;
  if (!serverId) return item;
  const s = await store();
  if (!s) return item;
  const fresh = await s.get(item.id);
  if (!fresh) return null;
  const targetUrl = `/v1/articles/${serverId}`;
  // 创建响应带回的版本就是这篇内容在服务端的当前版本。后续更新必须拿它当
  // `If-Match`：创建与更新之间若有人改过这篇，裸 PUT 会把对方的改动盖掉，
  // 而带上版本则会撞 409，进冲突流程由用户裁决。
  const version = binding.serverVersion == null ? null : String(binding.serverVersion);
  if (fresh.url === targetUrl && (fresh.ifMatch || !version)) return fresh;
  const rewritten = {
    ...fresh,
    kind: "article.update",
    method: "PUT",
    url: targetUrl,
    idempotencyKey: null,
    // 目标由这次创作自己创建（§5.2 的唯一例外）：`selfCreated` 允许在没拿到
    // 创建版本时 GET 补一次基准，其余未知基准一律转冲突。
    ifMatch: version,
    selfCreated: true,
    baselineKnown: Boolean(version),
    resourceKey: `article:${serverId}`,
    lastError: null,
  };
  await s.put(rewritten);
  return rewritten;
}

/**
 * 「未知基准版本不得裸保存」（§5.2）：没有可验证 `If-Match` 的更新项**不自动定版**。
 *
 * 曾经的做法是派发前 GET 一次目标、把拿到的当前版本写进 `If-Match` 再 PUT。
 * 那等于自己把乐观锁拆掉：伴侣在这段离线时间里改的内容会体现在这次 GET 里，
 * 用那个版本提交必然成功，草稿一盖上去对方的修改就没了，而且全程不产生 409，
 * 用户看不到任何异常。「拿得到最新版本」不等于「知道草稿派生自哪一版」。
 *
 * 所以现在的规则是：
 * - 有 `If-Match` → 直接发（服务端会做版本检查，真冲突会撞 409）；
 * - 由本队列自己刚创建的那一篇改写而来（`selfCreated`）→ 用创建响应的版本；
 *   万一当时没拿到版本，允许 GET 补一次——这篇是本次创作的产物，不存在
 *   "覆盖别人已有内容"的语义（§5.2 唯一例外）；
 * - 其余一律转 `conflict`（`lastError: "baseline_unknown"`）留在队列里等用户。
 *   用户在冲突面板选「覆盖服务端」才是显式授权，那条路径自己会去取最新版本。
 *
 * 返回 "ok"（可以直接发）/ "conflict"（已转冲突，取下一条）/ "gone"（记录已删）。
 */
async function requireBaseline(item) {
  if (item.kind !== "article.update") return "ok";
  // 判据是"基准是否**可验证**"，不是"有没有带上 If-Match"（§5.2）。两者看起来等价，
  // 但版本推进（advanceSameResourceBaselines）会给后续项填 `ifMatch`：若这里只看
  // `ifMatch`，一个入队时就没有基准的项会在前一条成功后被"喂"上一个版本，合取条件
  // 立刻放行，它随后覆盖掉的正是前一条刚写进去的内容。未知基准项只能转冲突。
  if (item.baselineKnown === true && item.ifMatch) return "ok";
  if (item.selfCreated === true) {
    const settled = await fetchSelfCreatedVersion(item);
    if (settled) return "ok";
  }
  const s = await store();
  if (!s) return "ok";
  const fresh = await s.get(item.id);
  if (!fresh) return "gone";
  await s.put({ ...fresh, status: "conflict", lastError: "baseline_unknown" });
  return "conflict";
}

/**
 * 一条 `article.update` 重放成功后，把服务端返回的新版本推进给同资源排在后面的
 * pending 项（§6.2「版本推进」）。不推进，同一篇文章排队的第二次更新会带着已经被
 * 自己推进掉的旧 `If-Match`，撞出一个并非真实并发的 409。
 *
 * 只推进**基准本来就可验证**的项（ATA5A）：`baselineKnown !== true` 的那条不知道自己
 * 派生自哪一版，给它一个版本号等于替它伪造基准，随后它就会无锁覆盖前一条刚写好的
 * 内容。这类项留在"未知基准 → 冲突"的路上，由用户在队列面板裁决。
 * 删除类不需要 `If-Match`，推进反而可能把它顶成一个 409 死信，所以也不动。
 */
async function advanceSameResourceBaselines(item, data) {
  if (!item || item.kind !== "article.update") return;
  const key = item.resourceKey || item.url || item.kind;
  if (!key) return;
  const version = data?.__etag ?? data?.version ?? null;
  if (version == null) return;
  const s = await store();
  if (!s) return;
  const next = String(version);
  const items = await s.getAll();
  for (const other of items) {
    if (other.id <= item.id) continue;
    if (other.kind !== "article.update" || other.status !== "pending") continue;
    if ((other.resourceKey || other.url || other.kind) !== key) continue;
    if (other.baselineKnown !== true) continue;
    if (String(other.ifMatch ?? "") === next) continue;
    await s.put({ ...other, ifMatch: next, lastError: null });
  }
}


/** 自己刚创建的文章：从服务端读回当前版本补进 `If-Match`（补不到就按冲突处理）。 */
async function fetchSelfCreatedVersion(item) {
  let version = null;
  try {
    const response = await sender({
      method: "GET",
      url: item.url,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
      __outboxSkip: true,
    });
    version = response?.data?.__etag ?? response?.data?.version ?? null;
  } catch {
    return false;
  }
  if (version == null) return false;
  const s = await store();
  if (!s) return false;
  const fresh = await s.get(item.id);
  if (!fresh) return false;
  await s.put({ ...fresh, ifMatch: String(version), baselineKnown: true });
  item.ifMatch = String(version);
  item.baselineKnown = true;
  return true;
}

/**
 * 幂等冲突里胜出者已经建好这篇文章（服务端直接给了 resource_id）。先把既有
 * 文章取回来确认它确实存在且可读，确认成功才按「已完成」收尾——内容已经在
 * 服务端了，标 conflict/dead 只会让用户重复处理。确认不下来（仍离线、资源
 * 不存在、无权访问）就返回 null，退回原有的保留式 conflict。
 */
async function completeResolvedCreate(item, resourceId) {
  let data = null;
  try {
    const response = await sender({
      method: "GET",
      url: `/v1/articles/${resourceId}`,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
    });
    data = response?.data ?? null;
  } catch (error) {
    if (error?.response?.status === 401) return "auth";
    return null;
  }
  if (data?.aid == null) return null;
  // 顺手把读到的版本带上：这条创建其实是"补认领"已有资源，后续更新同样要有
  // 基准，不能因为版本没记下来就走无锁 PUT。
  await bindResolvedArticle(item, {
    aid: resourceId,
    version: data.__etag ?? data.version ?? null,
  });
  await markDone(item);
  return "done";
}

/**
 * 评论的幂等冲突：同一把 key 的并发提交服务端只留了一条，并把赢家的 `cid` 直接
 * 带回。这条队列项和赢家是**同一次创作**——幂等键在入队时生成并随记录保存，重放
 * 用的就是它，正文不可能变成另一段话。所以确认赢家评论确实挂在这条时光轴上（含
 * 嵌套回复），且内容与本条载荷一致，就按已完成收尾；留在 `conflict` 只会让用户
 * 对着一条已经发出去的评论反复裁决。确认不下来（仍离线、那条评论读不到、内容对
 * 不上）返回 null，退回原有的保留式 conflict，绝不静默删内容。
 */
async function completeResolvedComment(item, resourceId) {
  if (!resourceId) return null;
  // 队列里的 url 形如 `/v1/timeline/<mid>/comments`，段序是 ""/v1/timeline/<mid>/…
  const mid = String(item.url || "").split("/")[3] || "";
  if (!mid) return null;
  let data = null;
  try {
    const response = await sender({
      method: "GET",
      url: `/v1/timeline/${mid}`,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
    });
    data = response?.data ?? null;
  } catch (error) {
    if (error?.response?.status === 401) return "auth";
    return null;
  }
  const winner = findCommentByCid(data?.comments, resourceId);
  if (!winner) return null;
  const expected = safeParse(item.body)?.content;
  if (typeof expected === "string" && String(winner.content ?? "").trim() !== expected.trim()) {
    return null;
  }
  await markDone(item);
  return "done";
}

/** 在评论树里按 `cid` 找那条评论（顶层 + 有限层回复，防御环与超深嵌套）。 */
function findCommentByCid(nodes, cid, depth = 0, seen = new Set()) {
  if (!Array.isArray(nodes) || depth > 8) return null;
  for (const node of nodes) {
    if (!node || typeof node !== "object" || seen.has(node)) continue;
    seen.add(node);
    if (String(node.cid ?? "") === String(cid)) return node;
    const hit = findCommentByCid(node.replies, cid, depth + 1, seen);
    if (hit) return hit;
  }
  return null;
}

/**
 * 统一的退避重试记账：累加 attempts、写下一次尝试时间，累计超过上限转死信。
 * 所有"这次没成、下次再试"的分支都必须走这里——否则队列每 2 秒空转一轮，
 * 永远到不了死信，用户也看不到失败原因（409 消歧的 GET 失败就是这种情形）。
 */
async function recordRetry(item, error) {
  const s = await store();
  if (!s) return "retry";
  const fresh = await s.get(item.id);
  if (!fresh) return "done";
  const status = error?.response?.status;
  const lastError = error?.message || (status ? `HTTP ${status}` : "network error");
  const attempts = (fresh.attempts || 0) + 1;
  if (attempts >= OUTBOX_MAX_ATTEMPTS) {
    await s.put({ ...fresh, attempts, status: "dead", lastError });
    return "dead";
  }
  const delay = BACKOFF_MS[Math.min(attempts - 1, BACKOFF_MS.length - 1)];
  await s.put({ ...fresh, attempts, nextAttemptAt: Date.now() + delay, lastError });
  return "retry";
}

async function handleReplayFailure(item, error) {
  const s = await store();
  if (!s) return "dead";
  const status = error?.response?.status;

  if (status === 401) return "auth";

  if (error?.response?.data?.detail?.code === "outbox_owner_mismatch") {
    // 服务端比对 `X-Offline-Owner` 与当前会话不一致：共享 Cookie 被另一个标签页
    // 换成了别人的账号。这条既不能发（会以别人的身份入库）也不能删（正文只有
    // 这一份），标上原因后暂停队列，等原账号重新登录再重放。
    const fresh = await s.get(item.id);
    if (fresh) await s.put({ ...fresh, lastError: "owner_mismatch" });
    return "auth";
  }

  if (status === 409 && (item.kind === "article.update")) {
    return handleUpdateConflict(item);
  }

  if (status === 409 && error?.response?.data?.detail?.code === "idempotency_conflict") {
    const detail = error.response.data.detail;
    const resourceId = detail.resource_id || null;
    const resourceType = detail.resource_type || "article";
    if (item.kind === "article.create" && resourceId && resourceType === "article") {
      const outcome = await completeResolvedCreate(item, resourceId);
      if (outcome) return outcome;
    }
    if (item.kind === "moment.comment" && resourceId && resourceType === "comment") {
      const outcome = await completeResolvedComment(item, resourceId);
      if (outcome) return outcome;
    }
    // 同一 key 的并发创建竞争：服务端已创建胜出的那条资源，本条是重复品。
    // 不能直接丢弃：胜出请求的文章已提交，但它的上传引用同步在另一个事务
    // 里，可能还没跑或失败。保留一次补同步机会——服务端的重放路径会幂等地
    // 重建引用。这里改标 conflict，让用户可见而不是静默删掉。文章按赢家 id
    // 补认领（后面还有更新要改键），评论没有后续写，确认过就当场收尾。
    const fresh = await s.get(item.id);
    if (fresh) {
      await s.put({
        ...fresh,
        status: "conflict",
        lastError: "idempotency_conflict",
        duplicateOf: resourceId,
      });
    }
    return "conflict";
  }

  if (status === 404 && (item.kind === "article.delete" || item.kind === "moment.delete")) {
    // 重放时资源已不存在：说明删除已经生效过，按成功处理。
    await s.delete(item.id);
    return "done";
  }

  const fresh = await s.get(item.id);
  if (!fresh) return "done";

  if (status && status >= 400 && status < 500) {
    // 校验类失败重放也不会成功：转死信，交由用户在队列面板处理。
    await s.put({ ...fresh, status: "dead", lastError: `HTTP ${status}` });
    return "dead";
  }

  // 网络类 / 5xx：退避重试；累计 8 次尝试仍失败转死信。
  return recordRetry(item, error);
}

/**
 * article.update 重放 409 的消歧：先拉服务端当前内容。
 * - 拉取失败（仍离线）：按可重试处理，下次再试；
 * - **本次 payload 携带的每一个字段**都能在服务端响应里读到、且逐字段全等：
 *   首次请求其实已生效，直接完成；
 * - 其余一律标记 conflict，等用户在队列面板选择「覆盖服务端」或「丢弃」。
 */
async function handleUpdateConflict(item) {
  let current = null;
  try {
    const aid = item.url.split("/").pop();
    const response = await sender({
      method: "GET",
      url: `/v1/articles/${aid}`,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
    });
    current = response?.data ?? null;
  } catch (error) {
    // 401 说明会话已失效：必须让队列整体暂停等重新登录，否则会每 2 秒
    // 重试一次 PUT+GET 空转（skipAuthInvalidation 已挡住全局处理，这里
    // 就得自己回 "auth"）。其余失败（离线/5xx）同样按普通退避记账，
    // 不能直接回 "retry"：那样 attempts 永远不涨，8 次上限形同虚设。
    if (error?.response?.status === 401) return "auth";
    return recordRetry(item, error);
  }

  const expected = safeParse(item.body) || {};
  const verdict = compareArticlePayload(expected, current);
  if (verdict.matched) {
    await markDone(item);
    return "done";
  }

  const s = await store();
  const fresh = await s.get(item.id);
  if (fresh) {
    await s.put({ ...fresh, status: "conflict", lastError: `version_conflict:${verdict.reason}` });
  }
  return "conflict";
}

/**
 * 逐字段比对（§6.3）：只有 payload **实际带到的每个字段**都能从服务端响应里
 * 读到并完全一致，才允许把 409 收敛成"首次请求已生效"。
 *
 * 只看 `title` + `blocks` 会误判：这条更新可能只改了 `tags`（或 visibility /
 * status / excerpt），而另一方已推进版本——标题与正文恰好相同就会删掉队列项，
 * 那次 `tags` 改动静默丢失。字段缺失（payload 没带）不参与判定；字段存在但
 * 服务端不回传（无法证明已生效）同样判为不匹配，宁可留在冲突列表让用户裁决。
 */
function compareArticlePayload(expected, current) {
  if (!current || typeof current !== "object") return { matched: false, reason: "unreadable" };
  const has = (name) => Object.prototype.hasOwnProperty.call(expected, name);
  const nullable = (value) => (value === undefined || value === "" ? null : value);
  const mismatch = (name) => ({ matched: false, reason: name });

  if (has("title") && String(expected.title ?? "") !== String(current.title ?? "")) return mismatch("title");
  if (has("excerpt") && nullable(expected.excerpt) !== nullable(current.excerpt)) return mismatch("excerpt");
  if (has("status") && String(expected.status ?? "") !== String(current.status ?? "")) return mismatch("status");
  if (has("visibility")) {
    // 两边的枚举拼法可能不同（PUT 提交小写下划线；比对时仍按同一归一化，
    // 免得大小写差异把"已生效"误判成冲突）。
    const local = normalizeVisibility(expected.visibility);
    const remote = normalizeVisibility(current.visibility);
    if (local !== remote || local === null) return mismatch("visibility");
  }
  if (has("partner_can_edit") && Boolean(expected.partner_can_edit) !== Boolean(current.partner_can_edit)) {
    return mismatch("partner_can_edit");
  }
  if (has("is_co_created") && Boolean(expected.is_co_created) !== Boolean(current.is_co_created)) {
    return mismatch("is_co_created");
  }
  if (has("tags")) {
    if (!Array.isArray(current.tags)) return mismatch("tags");
    if (normalizeTags(expected.tags).join("\u0000") !== normalizeTags(current.tags).join("\u0000")) {
      return mismatch("tags");
    }
  }
  if (has("blocks")) {
    if (!Array.isArray(current.blocks)) return mismatch("blocks");
    if (JSON.stringify(normalizeBlocks(expected.blocks)) !== JSON.stringify(normalizeBlocks(current.blocks))) {
      return mismatch("blocks");
    }
  }
  if (has("cover_url")) {
    // 服务端不回传该字段时无法证明已生效（旧版响应模型里没有 cover_url）。
    if (!Object.prototype.hasOwnProperty.call(current, "cover_url")) return mismatch("cover_unverifiable");
    if (nullable(expected.cover_url) !== nullable(current.cover_url)) return mismatch("cover_url");
  }
  // 密码字段永远无法回读比对：带密码的更新一律交给用户裁决。
  if (has("password")) return mismatch("password");
  return { matched: true, reason: "equal" };
}

function normalizeTags(tags) {
  if (!Array.isArray(tags)) return [];
  return tags
    .map((tag) => String(tag ?? "").trim())
    .filter(Boolean)
    .sort();
}

function safeParse(text) {
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function normalizeBlocks(blocks) {
  if (!Array.isArray(blocks)) return [];
  return blocks
    .map((block) => ({
      block_type: block?.block_type ?? "Paragraph",
      content: block?.content ?? "",
      sort_order: block?.sort_order ?? 0,
    }))
    .sort((a, b) => a.sort_order - b.sort_order);
}

// ---- 队列面板操作 ----

/** 用户选择「覆盖服务端」：以服务端当前版本重放（不带 If-Match）。 */
export async function overwriteConflict(item) {
  const s = await store();
  if (!s) return;
  const fresh = await s.get(item.id);
  if (!fresh) return;
  // 「覆盖服务端」是写操作：先确认归属，否则会拿当前会话去改别人名下的
  // 资源（无归属记录同样拒绝，理由同 retryDeadItem）。
  if (!belongsToCurrentAccount(fresh, currentUid())) return;
  try {
    const response = await sender({
      method: "GET",
      url: item.url,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
    });
    const version = response?.data?.__etag ?? response?.data?.version ?? null;
    await s.put({
      ...fresh,
      ifMatch: version == null ? null : String(version),
      // 「覆盖服务端」是用户对冲突的显式裁决，这次 GET 到的版本就是它认可的基准：
      // 必须同时置 `baselineKnown`，否则 requireBaseline 会把它退回冲突态，用户点
      // 多少次覆盖都发不出去（未知基准项本来也不允许被版本推进"喂"一个基准）。
      baselineKnown: version != null,
      status: "pending",
      nextAttemptAt: 0,
      attempts: 0,
      lastError: null,
    });
  } catch {
    // 拉不到当前版本（离线）：保留冲突态，稍后重试。
  }
  await refreshCounts();
  flushOutbox();
}

/** 冲突/死信项的重试（校验错误修复后）。 */
export async function retryDeadItem(item) {
  const s = await store();
  if (!s) return;
  const fresh = await s.get(item.id);
  if (!fresh) return;
  // 面板操作同样受归属约束：否则把别人的（或归属不明的）死信项置回
  // pending，就等于把它交给当前账号重放。
  if (!belongsToCurrentAccount(fresh, currentUid())) return;
  await s.put({ ...fresh, status: "pending", attempts: 0, nextAttemptAt: 0, lastError: null });
  await refreshCounts();
  flushOutbox();
}

/** 丢弃一个队列项（内容由用户在面板里查看/复制后自行处理）。 */
export async function dropOutboxItem(item) {
  const s = await store();
  if (!s) return;
  const fresh = await s.get(item.id);
  if (!fresh) return;
  // 与 retryDeadItem/overwriteConflict 同一道归属校验：丢弃是这条记录在本机的最后
  // 一次处理机会，拿别人的会话（或归属不明的旧记录）顺手删掉它，等于替另一个人决定
  // "这份没同步出去的正文不要了"。
  if (!belongsToCurrentAccount(fresh, currentUid())) return;
  await s.delete(item.id);
  await refreshCounts();
}

/** 登录成功后恢复队列（401 暂停的解除）。 */
export function resumeOutboxAfterAuth() {
  authPaused.value = false;
  flushOutbox();
}

export const outboxSummary = computed(() => ({
  pending: pendingCount.value,
  flushing: flushing.value,
  paused: authPaused.value,
}));
