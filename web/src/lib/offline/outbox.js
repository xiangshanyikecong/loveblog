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
// X-Content-Password），而是看载荷本身是否声明受保护或携带访问密码。

import { computed, ref } from "vue";
import { bindDraftToServerAid, resolveDraftServerAid } from "./drafts";
import { offlineStore } from "./db";
import { isProtectedContentPayload } from "./snapshots";

export const OUTBOX_MAX_ATTEMPTS = 8;
const BACKOFF_MS = [1000, 5000, 15000, 30000, 60000, 120000];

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

const pendingCount = ref(0);
const flushing = ref(false);
const authPaused = ref(false);
const lastQueueEmptyAt = ref(null);
const enqueuedNotice = ref(0); // 自增事件：新入队一条（横幅弹提示用）

export const outboxState = {
  pendingCount,
  flushing,
  authPaused,
  lastQueueEmptyAt,
  enqueuedNotice,
};

export function useOutbox() {
  return {
    pendingCount,
    flushing,
    authPaused,
    lastQueueEmptyAt,
    enqueuedNotice,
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

export async function countPending() {
  const s = await store();
  if (!s) return 0;
  return s.index("status").count("pending");
}

export async function listOutboxItems() {
  const s = await store();
  if (!s) return [];
  return s.getAll();
}

async function nextDispatchable() {
  const s = await store();
  if (!s) return null;
  const items = await s.getAll();
  // 归属账号必须在**读完队列之后**才取：`store()`/`getAll()` 都是异步的，
  // 等待期间换账号登录（LoginView.completeLogin 会清掉这个 key）会让先取到
  // 的旧 uid 把上一个账号的项选出来。
  const uid = currentUid();
  const dispatchable = items.filter(
    (item) => item.status === "pending" && belongsToCurrentAccount(item, uid),
  );
  dispatchable.sort((a, b) => a.id - b.id);
  const now = Date.now();
  return dispatchable.find((item) => (item.nextAttemptAt || 0) <= now) || null;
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

  // 归属账号必须在**入队当时**就确定。没有确定 uid 的写入一律不入队：
  // 这类记录之后无法证明属于谁，若被当成匿名放行或事后认领给某个账号，
  // 都可能把上一个账号的内容用当前会话提交出去。
  const ownerUid = currentUid();
  if (!ownerUid) return null;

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
  pendingCount.value = await countPending();
  enqueuedNotice.value += 1;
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
  try {
    for (;;) {
      if (authPaused.value || !isOnline.value) return;
      const item = await nextDispatchable();
      if (!item) {
        lastQueueEmptyAt.value = Date.now();
        return;
      }
      // 发送前按**当前**账号复验一次归属。选单与发出之间隔着 IndexedDB 的
      // await，换账号登录可能正好落在里面；复验把窗口收窄到"同一次同步代码
      // 之内"（发送本身的账号跳转竞态在 sender 那一跳，消不掉）。用 return
      // 而非 continue：换账号后旧账号的项本就选不到，15s 轮询会接手新账号。
      if (!belongsToCurrentAccount(item, currentUid())) return;
      const target = await retargetResolvedArticle(item);
      if (!target) return;
      try {
        const response = await replayItem(target);
        // 创建类重放成功：服务端返回的 aid 是这次本地创作第一次拿到的真实
        // id，记下来供编辑器与后续写操作使用，否则下次保存还会再建一篇。
        await bindResolvedArticle(target, response?.data);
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
  } finally {
    flushing.value = false;
    pendingCount.value = await countPending();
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
  pendingCount.value = await countPending();
}

/**
 * 把重放拿到的服务端 aid 与这次本地创作的句柄对上（顺带迁移草稿键）。
 * 只有创建类、且入队时带了 localId 的记录才需要。
 */
async function bindResolvedArticle(item, data) {
  if (!item || item.kind !== "article.create" || !item.localId) return;
  const serverId = data?.aid || null;
  if (!serverId) return;
  await bindDraftToServerAid(item.localId, serverId);
}

/**
 * 创建类队列项的本地句柄已经解析出服务端 id（上一次重放成功，或幂等冲突
 * 返回了既有资源）：这条还排着队的 POST 其实是在重复创建同一篇内容，改写
 * 成对既有文章的 PUT。改写结果落回队列，免得每轮派发重算一遍。
 */
async function retargetResolvedArticle(item) {
  if (item.kind !== "article.create" || !item.localId) return item;
  const serverId = await resolveDraftServerAid(item.localId);
  if (!serverId) return item;
  const s = await store();
  if (!s) return item;
  const fresh = await s.get(item.id);
  if (!fresh) return null;
  const targetUrl = `/v1/articles/${serverId}`;
  if (fresh.url === targetUrl) return fresh;
  const rewritten = {
    ...fresh,
    kind: "article.update",
    method: "PUT",
    url: targetUrl,
    idempotencyKey: null,
    // 覆盖的是这次创作自己刚落到服务端的那一篇，不参与乐观锁：本地这份
    // 内容更新，重放顺序即最终内容。
    ifMatch: null,
    lastError: null,
  };
  await s.put(rewritten);
  return rewritten;
}

/**
 * 幂等冲突里胜出者已经建好这篇文章（服务端直接给了 resource_id）。先把既有
 * 文章取回来确认它确实存在且可读，确认成功才按「已完成」收尾——内容已经在
 * 服务端了，标 conflict/dead 只会让用户重复处理。确认不下来（仍离线、资源
 * 不存在、无权访问）就返回 null，退回原有的保留式 conflict。
 */
async function completeResolvedCreate(item, resourceId) {
  try {
    const response = await sender({
      method: "GET",
      url: `/v1/articles/${resourceId}`,
      skipAuthInvalidation: true, // 同 replayItem：401 交给暂停逻辑，不清离线数据
    });
    if (response?.data?.aid == null) return null;
  } catch (error) {
    if (error?.response?.status === 401) return "auth";
    return null;
  }
  await bindResolvedArticle(item, { aid: resourceId });
  await markDone(item);
  return "done";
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
    // 同一 key 的并发创建竞争：服务端已创建胜出的那条资源，本条是重复品。
    // 不能直接丢弃：胜出请求的文章已提交，但它的上传引用同步在另一个事务
    // 里，可能还没跑或失败。保留一次补同步机会——服务端的重放路径会幂等地
    // 重建引用。这里改标 conflict，让用户可见而不是静默删掉。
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
 * - 服务端内容已等于待写内容：首次请求其实已生效，直接完成；
 * - 否则标记 conflict，等用户在队列面板选择「覆盖服务端」或「丢弃」。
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
  const serverTitle = current?.title ?? "";
  const serverBlocks = JSON.stringify(normalizeBlocks(current?.blocks));
  const localBlocks = JSON.stringify(normalizeBlocks(expected.blocks));
  if (serverTitle === (expected.title ?? "") && serverBlocks === localBlocks) {
    await markDone(item);
    return "done";
  }

  const s = await store();
  const fresh = await s.get(item.id);
  if (fresh) await s.put({ ...fresh, status: "conflict", lastError: "version_conflict" });
  return "conflict";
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
      status: "pending",
      nextAttemptAt: 0,
      attempts: 0,
      lastError: null,
    });
  } catch {
    // 拉不到当前版本（离线）：保留冲突态，稍后重试。
  }
  pendingCount.value = await countPending();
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
  pendingCount.value = await countPending();
  flushOutbox();
}

/** 丢弃一个队列项（内容由用户在面板里查看/复制后自行处理）。 */
export async function dropOutboxItem(item) {
  const s = await store();
  if (!s) return;
  await s.delete(item.id);
  pendingCount.value = await countPending();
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
