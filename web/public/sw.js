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

const APP_ORIGIN = self.location.origin;
const CACHE_NAME = "love-node-v1";
// 运行时缓存（P2，见 docs/design/WEB_OFFLINE_WEAK_NETWORK_DESIGN.md §7）：
// 与应用壳缓存分开命名，登出时单独清理。
// v1 → v2：v1 里可能已经存过密码保护内容的图片/响应（旧规则只看请求头），
// 改名让 activate 时整份作废，不必等用户手动清缓存。
// v2 → v3：旧谓词逐字比较 "password_protected"，认不出时光轴/活动那套首字母
// 大写的枚举 "Encrypted"（见 §2.1），那份响应可能已经落盘。同样靠改名整份作废。
// v3 → v4：v3 里的 /uploads/ 图片只凭应用追加的 love_cache=public 查询参数就
// 落盘过——那是客户端自证，不是服务端证明（见 §7.1）。改用服务端响应头
// X-Love-Media-Cache: public 作硬条件后，旧条目来源已不可信，整份作废。
const RUNTIME_CACHE_NAME = "love-node-runtime-v4";
const RUNTIME_CACHE_MAX_ENTRIES = 300;
const APP_SHELL = ["/", "/index.html", "/manifest.webmanifest", "/icons/icon.svg", "/icons/icon-maskable.svg"];

// 应用给「已确认公开」资源追加的缓存标记（见 src/lib/api.js 的
// PUBLIC_ASSET_CACHE_PARAM 与 src/lib/offline/snapshots.js 的登记条件）。
const PUBLIC_ASSET_CACHE_PARAM = "love_cache";
const PROTECTED_VISIBILITY = "password_protected";

// 私有快照按账号隔离：src/lib/api.js 会给下面这批只读接口追加 love_uid=<当前账号>
// （取自 localStorage 的 love_uid，登出即删除）。缓存键就是完整 URL，标记天然把
// 不同账号的响应分开；未登录、换账号、或登出之后重放的请求都对不上上一个会话的
// 条目，拿不到别人的 JSON。没有标记的请求一律不拦截、不缓存、也不回退读缓存。
const SESSION_PARAM = "love_uid";

// 失效栅栏：登出清库时可能仍有清库之前发出的读请求没落地，完成时会把私有响应重新
// 写进共享电脑上的缓存。每次清库把代号 +1，写入前后都核对代号，旧会话的写入就被丢弃；
// 新会话的请求带的是新代号，照常缓存。Service Worker 被回收时挂起的 fetch 回调一并作废，
// 所以内存里的代号足够覆盖这个竞争窗口。
let cacheEpoch = 0;

// 允许离线回退的只读 API（network-first）。只收录情侣双方的私有内容，
// 绝不缓存 /v1/listen/**（R8.4 永不持久化）、/v1/admin/**、/v1/auth/**、
// /v1/push/**。
//
// 密码保护内容的排除条件（与 src/lib/offline/snapshots.js 同一判定）：
// **以响应体里的可见性字段为准** —— 任一条目 visibility === "password_protected"
// 或 requires_password === true 就整份不缓存。X-Content-Password 请求头只作为
// 额外的否定信号保留：作者/伴侣访问自己的受保护内容时前端并不带这个头，
// 只看头等于没判。
const API_READONLY_CACHE = [
  /^\/v1\/dashboard$/,
  /^\/v1\/timeline$/,
  /^\/v1\/timeline\/memories$/,
  /^\/v1\/articles$/,
  /^\/v1\/articles\/[^/]+$/,
  /^\/v1\/albums$/,
  /^\/v1\/albums\/[^/]+$/,
  /^\/v1\/checkins$/,
];

// axios baseURL 默认为 "/api"，请求 URL 形如 /api/v1/...；自托管自定义
// baseURL 时可能直接是 /v1/...。统一剥掉 "/api" 前缀再匹配。
function normalizeApiPath(pathname) {
  return pathname.startsWith("/api/") ? pathname.slice(4) : pathname;
}

function isCacheableApiRequest(req, url) {
  if (req.headers && req.headers.get("x-content-password")) return false;
  const path = normalizeApiPath(url.pathname);
  return API_READONLY_CACHE.some((pattern) => pattern.test(path));
}

// 与 src/lib/offline/snapshots.js 同一套判定（SW 是独立脚本，无法 import，
// 两处必须手工保持同步）：可见性有两种拼法（文章/相册小写下划线，时光轴/活动
// 首字母大写且没有 is_encrypted 字段），先归一化再判；认不出的取值按受保护处理。
const VISIBILITY_ALIASES = {
  private: "private",
  partnersonly: "partners_only",
  partneronly: "partners_only",
  guestviewable: "guest_viewable",
  public: "public",
  passwordprotected: PROTECTED_VISIBILITY,
  encrypted: "encrypted",
};

function normalizeVisibility(value) {
  if (typeof value !== "string") return null;
  const key = value.trim().toLowerCase().replace(/[\s_-]+/g, "");
  if (!key) return null;
  return VISIBILITY_ALIASES[key] ?? "unknown";
}

function isProtectedVisibilityValue(value) {
  const normalized = normalizeVisibility(value);
  if (normalized === null) return false;
  return normalized === PROTECTED_VISIBILITY || normalized === "encrypted" || normalized === "unknown";
}

/**
 * 响应体里是否含密码保护/加密内容（逐资源判，命中一条即整份视为受保护）。
 * 与 src/lib/offline/snapshots.js 的同名判定保持一致（SW 是独立脚本，无法 import）。
 * 载荷自带访问密码字段也算受保护：口令进缓存就是明文躺在本机。
 */
function isProtectedContentPayload(value, depth = 0) {
  if (!value || typeof value !== "object" || depth > 6) return false;
  if (Array.isArray(value)) {
    return value.some((entry) => isProtectedContentPayload(entry, depth + 1));
  }
  if (value.requires_password === true || value.is_encrypted === true) return true;
  if (isProtectedVisibilityValue(value.visibility)) return true;
  if (hasAccessPasswordField(value, depth)) return true;
  return Object.values(value).some((entry) => isProtectedContentPayload(entry, depth + 1));
}

const ACCESS_PASSWORD_FIELDS = ["password", "access_password", "content_password"];

function hasAccessPasswordField(value, depth = 0) {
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
 * 媒体能否进运行时缓存：两个条件缺一不可。
 * 1. 应用按**数据**（visibility === "public" 的响应）标记过这条 URL；
 * 2. 服务端在响应里自己声明这是匿名可访问的公开媒体
 *    （`X-Love-Media-Cache: public`，由 /uploads 的逐文件鉴权顺带算出）。
 * 查询参数只是应用侧的意图提示，**不是**公开性的证明：已登录用户请求私有图片
 * 同样拿到 200，只认参数就会把私有媒体写进按 URL 索引、跨账号共享的缓存里。
 * 真正的判据是服务端这条头——它只在"匿名也能访问"时出现。
 */
const SERVER_MEDIA_CACHE_HEADER = "x-love-media-cache";

function isServerAttestedPublicMedia(res) {
  return String(res?.headers?.get(SERVER_MEDIA_CACHE_HEADER) || "").toLowerCase() === "public";
}

/** 媒体是否由应用显式标记为公开可缓存（标记来自数据，不来自请求头）。 */
function isAppMarkedPublicMedia(url) {
  return url.searchParams.get(PUBLIC_ASSET_CACHE_PARAM) === "public";
}

function isImagePathResponse(res) {
  const type = res?.headers?.get("content-type") || "";
  return type.startsWith("image/");
}

// ---- 受保护响应的善后（§7.1）----
//
// "这份内容不许落盘"必须同时做到三件事：拒写新副本、删掉本机之前那份明文副本、
// 以及挡住更早发出但更晚落盘的在途响应把旧正文写回来。第三条是竞态：文章改成
// 密码保护之前发出的请求，其响应可能晚于改保护之后的请求到达，没有栅栏的话缓存
// 会重新出现一份旧正文，network-first 在断网时就会把它交出去。
//
// 栅栏是内存里的、按资源路径（去掉 love_uid 变体）计时失效的：只在一段短窗口内
// 拦截写回，不给"这条资源永远不再被缓存"的副作用。SW 重启即清空——重启意味着
// 页面重新拉取，判据会重新算一遍。
const PROTECTED_FENCE_MS = 30000;
const protectedFences = new Map();
// 栅栏的**设立时刻**另外记一份台账，保留时间比 30s 窗口长得多。`isFenced` 一到期就把
// protectedFences 里的记录删掉，只靠那张表的话，"检查通过 → 栅栏立起 → 栅栏过期 → 记录被
// 删 → 写入才提交"这一种交错就认不出来了，副本会在撤权清理之后落回缓存。台账只用于事后补判
// （`fenceRaisedSince`），不参与"这一刻是否受保护"，所以放宽保留时间不会让任何资源永久不落缓存。
const FENCE_LEDGER_MS = 10 * 60 * 1000;
const FENCE_LEDGER_MAX = 256;
const fenceLedger = new Map(); // 资源键 -> 最近一次立栅栏的时刻

function noteFenceRaised(key, raisedAt) {
  if (fenceLedger.size >= FENCE_LEDGER_MAX) {
    const now = Date.now();
    for (const [entryKey, at] of fenceLedger) {
      if (now - at > FENCE_LEDGER_MS) fenceLedger.delete(entryKey);
    }
  }
  if (!(fenceLedger.get(key) >= raisedAt)) fenceLedger.set(key, raisedAt);
}

// 密级变更后的一小段窗口内，非媒体（API JSON）响应一律不落运行时缓存：刚被清掉的
// 列表副本可能正有一份"判定之前发出、判定之后返回"的旧响应在途，放行它就等于把明文
// 重新写回来。窗口只影响这 30s 内的缓存积累，不影响页面拿真实响应。
let jsonFenceUntil = 0;
let jsonFenceRaisedAt = 0; // 同上：窗口过去之后，在途写入仍要能认出"清理之后才提交"
const UPLOAD_REF_PATTERN = /\/uploads\/[^"'()\s<>?#,;&=\\]*/g;

function fenceKeyOf(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    parsed.searchParams.delete("love_uid"); // 同一资源的账号变体共用一把栅栏
    return parsed.pathname;
  } catch {
    return String(rawUrl || "");
  }
}

const ALL_MEDIA_FENCE = "*";

function isFenced(rawUrl) {
  const now = Date.now();
  const blanket = protectedFences.get(ALL_MEDIA_FENCE);
  if (blanket && blanket > now && String(rawUrl).includes("/uploads/")) return true;
  const until = protectedFences.get(fenceKeyOf(rawUrl));
  if (!until) return false;
  if (until > now) return true;
  protectedFences.delete(fenceKeyOf(rawUrl));
  return false;
}

/** 从受保护载荷里抠出它引用过的 /uploads/ 路径，一并清掉本机那份图片副本。 */
function collectUploadRefs(value, out = [], depth = 0) {
  if (depth > 6 || value == null) return out;
  if (typeof value === "string") {
    for (const match of value.matchAll(UPLOAD_REF_PATTERN)) out.push(match[0]);
    return out;
  }
  if (Array.isArray(value)) {
    for (const entry of value) collectUploadRefs(entry, out, depth + 1);
    return out;
  }
  if (typeof value === "object") {
    for (const entry of Object.values(value)) collectUploadRefs(entry, out, depth + 1);
  }
  return out;
}

/**
 * 受保护载荷里的资源标识（§7.1 的跨副本清理）。与 src/lib/offline/snapshots.js 的
 * RESOURCE_ID_FIELDS 保持一致：一篇文章改成密码保护后，它的摘要同时存在于详情 URL 与
 * 列表 URL 两份独立缓存条目里，只删触发那条响应会留下列表那份明文。
 */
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
      continue;
    }
    collectResourceIds(inner, out, depth + 1);
  }
  return out;
}

/**
 * 把资源标识编成正文匹配式：带引号出现（JSON 字符串值）最可靠，长标识额外允许裸出现
 * 一次（数字 id 序列化成 `"mid": 12` 时没有引号）。短数字不做裸匹配——满屏的 `3`
 * 会把整个缓存误删成"看起来清干净了"。
 */
function idPatterns(ids) {
  const out = [];
  for (const raw of ids || []) {
    const id = String(raw).trim();
    if (!id) continue;
    const esc = id.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    out.push(new RegExp(`["']${esc}["']`));
    if (id.length >= 8) out.push(new RegExp(`(^|[^0-9A-Za-z])${esc}([^0-9A-Za-z]|$)`));
  }
  return out;
}

/** 标识认不出来时整批清 JSON 副本：宁可重新联网拉一次，也不留"可能含它"的那份。 */
async function purgeRuntimeJsonCopies(ids, { fence = false } = {}) {
  try {
    const cache = await caches.open(RUNTIME_CACHE_NAME);
    const entries = await cache.keys();
    const patterns = idPatterns(ids);
    // 只有"应用确认刚刚发生了密级变更"那条路才立全局 JSON 栅栏（LOVE_PURGE_MEDIA_CACHE）。
    // SW 自己判定为受保护的响应每次都立栅栏的话，一条常年含加密项的列表就会把 JSON 缓存
    // 永久关死——离线可浏览性没换来额外的隐私，那份响应本来也不会被缓存。
    if (fence) {
      const raisedAt = Date.now();
      jsonFenceUntil = Math.max(jsonFenceUntil, raisedAt + PROTECTED_FENCE_MS);
      jsonFenceRaisedAt = Math.max(jsonFenceRaisedAt, raisedAt);
    }
    await Promise.all(
      entries.map(async (entry) => {
        let url;
        try {
          url = new URL(entry.url);
        } catch {
          return false;
        }
        if (url.origin !== self.location.origin) return false;
        // 媒体由 purgeCachedMedia 按路径处理，这里只管 API 响应。
        if (url.pathname.startsWith("/uploads/")) return false;
        const res = await cache.match(entry);
        if (!res) return false;
        if (!String(res.headers.get("content-type") || "").includes("json")) return false;
        if (patterns.length) {
          let text = "";
          try {
            text = await res.clone().text();
          } catch {
            text = "";
          }
          if (!patterns.some((pattern) => pattern.test(text))) return false;
        }
        return cache.delete(entry);
      }),
    );
  } catch {
    // 清理失败不阻塞真实响应；下一次判定还会再清。
  }
}

async function purgeProtectedCopies(req, payload, epoch = cacheEpoch) {
  fenceProtectedResource(req.url);
  if (epoch !== cacheEpoch) return;
  try {
    const cache = await caches.open(RUNTIME_CACHE_NAME);
    const target = fenceKeyOf(req.url);
    const refs = new Set(collectUploadRefs(payload));
    const keys = await cache.keys();
    await Promise.all(
      keys
        .filter((entry) => {
          if (fenceKeyOf(entry.url) === target) return true;
          try {
            return refs.has(new URL(entry.url).pathname);
          } catch {
            return false;
          }
        })
        .map((entry) => cache.delete(entry)),
    );
  } catch {
    // 清理失败不阻塞真实响应；下一次判定还会再清。
  }
  // 同一资源的其它副本（列表 URL 里的那条摘要）按标识一起清掉。
  await purgeRuntimeJsonCopies(collectResourceIds(payload));
}

function fenceProtectedResource(rawUrl) {
  const now = Date.now();
  const key = fenceKeyOf(rawUrl);
  protectedFences.set(key, now + PROTECTED_FENCE_MS);
  noteFenceRaised(key, now);
}

/**
 * 这条 URL 的栅栏是不是在 `sinceMs` 之后才立起来的。用来认出"检查通过之后、写入提交之前"
 * 才生效的撤权：那种栅栏 `isFenced` 在写入前根本看不见，只能在提交后按**设立时间**补判。
 * 查的是台账而不是 `protectedFences`：栅栏可能已经到期、记录也已经被 `isFenced` 顺手删掉，
 * 但它代表的那次撤权判定仍然算数——那一刻在途的写入照样不该留下副本。
 */
function fenceRaisedSince(rawUrl, sinceMs) {
  const raised = (at) => typeof at === "number" && at >= sinceMs;
  if (String(rawUrl).includes("/uploads/") && raised(fenceLedger.get(ALL_MEDIA_FENCE))) return true;
  return raised(fenceLedger.get(fenceKeyOf(rawUrl)));
}

async function putRuntimeCache(req, res, epoch = cacheEpoch) {
  if (epoch !== cacheEpoch) return;
  if (isFenced(req.url)) return; // 该资源刚被判为受保护：在途旧响应不许写回
  const checkedAt = Date.now(); // 上面这次栅栏判定的生效时刻，提交后要按它复核
  let isMedia = false;
  try {
    isMedia = new URL(req.url).pathname.startsWith("/uploads/");
  } catch {
    return;
  }
  // 刚发生过密级变更：JSON 副本整批暂停落盘，挡住在途的旧列表响应把明文写回来。
  if (!isMedia && Date.now() < jsonFenceUntil) return;
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  // caches.open 期间可能刚好登出：再核对一次，避免把缓存重新建回来。
  if (epoch !== cacheEpoch) return;
  // 最后一次 await 之后再确认一次栅栏：`caches.open` 期间同路径可能刚好收到撤权判定。
  if (isFenced(req.url)) return;
  await cache.put(req, res.clone());
  // `cache.put` 本身也是一个提交点：它把副本写回去的这一刻，可能正好晚于 `deleteMediaCopies`
  // 的快照（它只删调用时已存在的条目），于是这次写入逃过了那次清理。按栅栏的**设立时刻**复核，
  // 命中就把刚写进去的这一条删掉——保证"撤权删除"不可能被一次已在途的写入重新填满。
  // JSON 那一侧同理：`jsonFenceRaisedAt` 记下整批暂停落盘是什么时候抬起来的，窗口在本次写入
  // 期间才抬起的话，这份旧正文同样是在撤权清理之后落回缓存的；窗口是否已经过去不影响这个判断。
  const fenceLanded =
    fenceRaisedSince(req.url, checkedAt) || (!isMedia && jsonFenceRaisedAt >= checkedAt);
  if (fenceLanded) {
    await cache.delete(req);
    return;
  }
  const keys = await cache.keys();
  while (keys.length > RUNTIME_CACHE_MAX_ENTRIES) {
    const oldest = keys.shift();
    await cache.delete(oldest);
  }
}

// 判定要读响应体，所以缓存写入不阻塞页面拿到响应；任何失败最多
// 就是"这一次没缓存上"，绝不能把真实响应换成缓存兜底。调用方用
// event.waitUntil 延长事件寿命，否则 worker 可能在响应交付后、落盘前被回收。
function cacheApiResponseUnlessProtected(req, res, epoch = cacheEpoch) {
  return Promise.resolve()
    .then(async () => {
      const payload = await res.clone().json();
      if (isProtectedContentPayload(payload)) {
        // 与快照入口同一套动作：拒写 + 删除既有副本 + 立栅栏（§7.1）。
        await purgeProtectedCopies(req, payload, epoch);
        return;
      }
      await putRuntimeCache(req, res, epoch);
    })
    .catch(() => {});
}

function withNotificationId(link, nid) {
  // Notification links are server-controlled, but a restored archive could
  // smuggle an absolute cross-origin URL (see _safe_notification_link on the
  // backend). Never navigate off-origin from a notification tap; default to
  // the in-app notifications page instead.
  let target;
  try {
    target = new URL(link || "/notifications", APP_ORIGIN);
  } catch {
    target = new URL("/notifications", APP_ORIGIN);
  }
  if (target.origin !== APP_ORIGIN) {
    target = new URL("/notifications", APP_ORIGIN);
  }
  if (nid) {
    target.searchParams.set("_nid", nid);
  }
  return target.toString();
}

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) => cache.addAll(APP_SHELL).catch(() => {}))
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME && k !== RUNTIME_CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

// 登出清库联动：页面通过 postMessage 通知 SW 清空运行时缓存（图片 +
// 只读 API 快照）。应用壳是公开静态资源，无需清理。覆盖共享电脑场景。
/**
 * 清掉运行时缓存里的媒体与相关 JSON 副本（应用发来 LOVE_PURGE_MEDIA_CACHE 时）。
 * 应用是唯一知道"这篇内容刚刚变成受保护"的地方：SW 只能看到那一份响应体，
 * 而受保护响应通常已经不含配图地址，靠载荷里的引用删不干净。整批清媒体是
 * 可接受的代价——触发点必然在线（刚拿到响应），代价只是重新拉一次图片。
 * `ids` 带上时顺带清掉正文提到这些资源的 API 副本（列表快照那条路径）。
 */
async function purgeCachedMedia(paths, ids) {
  fenceAllMedia(paths);
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  const keys = await cache.keys();
  const wanted = Array.isArray(paths) && paths.length ? new Set(paths) : null;
  await Promise.all(
    keys
      .filter((entry) => {
        try {
          const pathname = new URL(entry.url).pathname;
          if (!pathname.startsWith("/uploads/")) return false;
          return !wanted || wanted.has(pathname);
        } catch {
          return false;
        }
      })
      .map((entry) => cache.delete(entry)),
  );
  await purgeRuntimeJsonCopies(Array.isArray(ids) ? ids : [], { fence: true });
}

/** 应用登记的公开媒体在判定变更后一律立栅栏，挡住仍在途的图片响应写回。 */
function fenceAllMedia(paths) {
  const now = Date.now();
  const until = now + PROTECTED_FENCE_MS;
  if (Array.isArray(paths) && paths.length) {
    for (const path of paths) {
      protectedFences.set(path, until);
      noteFenceRaised(path, now);
    }
    return;
  }
  protectedFences.set(ALL_MEDIA_FENCE, until);
  noteFenceRaised(ALL_MEDIA_FENCE, now);
}

self.addEventListener("message", (event) => {
  if (event.data?.type === "LOVE_PURGE_MEDIA_CACHE") {
    event.waitUntil(purgeCachedMedia(event.data?.paths, event.data?.ids).catch(() => {}));
  }
  if (event.data?.type === "LOVE_CLEAR_OFFLINE_CACHE") {
    cacheEpoch += 1;
    const epoch = cacheEpoch;
    event.waitUntil(
      caches.delete(RUNTIME_CACHE_NAME).then(() => {
        // 清库之后又有新的清库请求（快速登出/登录）：再删一次，保证收敛到空缓存。
        if (epoch !== cacheEpoch) return caches.delete(RUNTIME_CACHE_NAME);
        return undefined;
      }),
    );
  }
});

// ── 公开媒体的在线复验 ────────────────────────────────────────────
//
// Cache API 的副本不受 HTTP 缓存那套 `must-revalidate` 约束：`caches.match()`
// 命中就直接返回，服务端根本收不到请求，也就没有 401/403 来告诉它"这张图已经
// 不公开了"。nginx 那段注释保证的是**浏览器 HTTP 缓存**每次回源（见
// nginx/conf.d/love-journal.conf），对这里的副本无效。所以在线命中必须自己先问
// 服务端一次再决定交不交缓存：
//   304 + public   → 仍然公开且没变，交缓存；
//   304 + private  → ETag 是按 `mtime-size` 算的，可见性改动不碰文件，所以"没变"
//                    绝不等于"还公开"：同样按判定收紧处理（删副本 + 栅栏 + 重取）；
//   200 + public   → 仍然公开但内容换了，交新响应并刷新副本；
//   401/403/404/410 → 判定已收紧，先给该路径立栅栏再删本机全部同路径副本，把服务端
//                    的错误透传出去（不立栅栏的话，同一路径上更早发出的那条公开响应
//                    会在删除之后回来，把旧图原样写回缓存）；
//   200 但不再 public → 同样删副本（私有图仍可正常返回给这个人）；
//   其它（5xx、网络失败）→ 服务端没给出"不许看"的判定，保留副本并按离线回退处理。
// 离线回退本身的隐私策略由设计文档定义，这里不改动它。
async function deleteMediaCopies(request) {
  let pathname;
  try {
    pathname = new URL(request.url).pathname;
  } catch {
    return;
  }
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  const keys = await cache.keys();
  // 同一张图可能存有带其它账号标记的同路径变体，一起删，别给离线回退留后门。
  const samePath = keys.filter((entry) => {
    try {
      return new URL(entry.url).pathname === pathname;
    } catch {
      return false;
    }
  });
  await Promise.all(samePath.map((entry) => cache.delete(entry)));
}

/** 带 ETag 的复验请求：命中 304 时只回头，不重下正文。 */
function revalidateMedia(request, cached) {
  let etag = null;
  try {
    etag = cached?.headers?.get("etag") || null;
  } catch {
    etag = null;
  }
  const headers = etag ? { "If-None-Match": etag } : {};
  // `no-store`：复验要的是服务端此刻的判定，不能又被本地缓存答一遍。
  return fetch(request.url, { method: "GET", headers, credentials: "same-origin", cache: "no-store" });
}

function mediaAccessRevoked(res) {
  return res.status === 401 || res.status === 403 || res.status === 404 || res.status === 410;
}

async function servePublicMedia(request, event, epoch) {
  const cached = await caches.match(request).catch(() => undefined);
  // 刚立过栅栏（密级变更）：那份副本已经不可信，直接走网络重新判定。
  if (!cached || isFenced(request.url)) {
    return fetch(request).then((res) => {
      if (
        res &&
        res.status === 200 &&
        isImagePathResponse(res) &&
        isServerAttestedPublicMedia(res) &&
        !isFenced(request.url)
      ) {
        event.waitUntil(putRuntimeCache(request, res, epoch).catch(() => {}));
      }
      return res;
    });
  }
  let probe;
  // 这次复验的发起时刻：请求在路上的这段时间里，同路径的另一个请求可能刚刚收到撤权判定。
  const probeStartedAt = Date.now();
  // 这份副本此刻是否已经不可信：栅栏还有效，或是在这次复验发起之后才立起来过——后者哪怕
  // 窗口已经过去、`protectedFences` 里的记录已被 `isFenced` 顺手删掉也算，台账留着设立时刻。
  const revokedWhileProbing = () =>
    isFenced(request.url) || fenceRaisedSince(request.url, probeStartedAt);
  try {
    probe = await revalidateMedia(request, cached);
  } catch {
    // 断网/请求本身失败：交缓存，这正是它存在的意义。但"这条路径刚被判为受保护"是例外：
    // 栅栏来自同一路径上另一条请求刚刚收到的撤权判定，那份副本已经被证明不可信，此刻哪怕
    // 复验没做成也不能再交出去（离线时看到一张破图，比重新看到一张已经收紧权限的图好）。
    if (revokedWhileProbing()) {
      event.waitUntil(deleteMediaCopies(request).catch(() => {}));
      return Response.error();
    }
    return cached;
  }
  if (probe.status === 304) {
    // 条件命中不代表"权限没变"：ETag 由文件的 `mtime-size` 拼成，把文章从公开改成私密
    // 既不重传文件也不改大小，于是服务端回的正是 304——但 304 上照样带着
    // `X-Love-Media-Cache`。所以这里必须重看那个标记，否则同路径副本会一直留着，
    // 断网时照旧交得出去，而这跟"服务端还没给判定"的离线回退是两回事。
    if (isServerAttestedPublicMedia(probe)) {
      // `304 + public` 只证明服务端**处理那次请求的那一刻**它是公开的。如果在这条复验发出
      // 之后、304 到达之前，同路径的另一个请求已经收到 403 并清完副本，那 `cached` 这个早就
      // 读进内存的对象就是撤权前的那份——删除缓存条目撤不回它，交出去等于把已撤权的图又显示一次。
      if (revokedWhileProbing()) {
        event.waitUntil(deleteMediaCopies(request).catch(() => {}));
        // 同样交一次不带条件头的普通请求：还能读的人看到图（私有，不会再落缓存），
        // 读不到的人拿到 401/403——两种都比交那份旧副本正确。
        return fetch(request.url, { method: "GET", credentials: "same-origin", cache: "no-store" });
      }
      return cached;
    }
    fenceProtectedResource(request.url);
    event.waitUntil(deleteMediaCopies(request).catch(() => {}));
    // 304 没有正文，交给页面等于一张坏图。补一次不带条件头的普通请求：还能读的人
    // 看到图（私有，不会再落缓存），读不到的人拿到 401/403——都比交旧副本正确。
    return fetch(request.url, { method: "GET", credentials: "same-origin", cache: "no-store" });
  }
  const readable = probe.status >= 200 && probe.status < 300;
  const stillPublic = readable && isServerAttestedPublicMedia(probe);
  if (mediaAccessRevoked(probe) || (readable && !stillPublic)) {
    // 判定收紧了：要么已经读不到（401/403/404/410 原样透给页面），要么只有这个
    // 人还能读（私有图照常返回），两种情况本机都不该再留一份可离线交出的副本。
    // 先立栅栏再删：同一路径上更早发出的那条公开响应可能此刻还在路上，删完再被它
    // 写回来就等于什么都没做（`putRuntimeCache` 只认栅栏）。窗口是 PROTECTED_FENCE_MS。
    fenceProtectedResource(request.url);
    event.waitUntil(deleteMediaCopies(request).catch(() => {}));
    return probe;
  }
  if (stillPublic) {
    if (probe.status === 200 && isImagePathResponse(probe) && !isFenced(request.url)) {
      event.waitUntil(putRuntimeCache(request, probe, epoch).catch(() => {}));
    }
    return probe;
  }
  // 服务端暂时出错（5xx 等）：既不删副本，也不谎称这是刚验过的公开图。
  // 例外是这条路径刚被同路径的另一个请求判为受保护（含"栅栏已过期但清理就在这期间"）：
  // 那次撤权才是有效判定，这次的 5xx 只是它之后的抖动，不能拿它当"离线兜底"把已撤权的副本交出去。
  if (revokedWhileProbing()) {
    event.waitUntil(deleteMediaCopies(request).catch(() => {}));
    return probe;
  }
  return cached;
}

// ── Offline caching strategy ──────────────────────────────────────
// - Navigation requests: network-first, fall back to cached shell.
// - Same-origin static assets: stale-while-revalidate.
// - Whitelisted read-only API calls (dashboard/timeline/articles/albums/
//   checkins): network-first, fall back to the last successful JSON copy.
//   Only requests the app marked with love_uid are intercepted, so entries are
//   partitioned per account; responses whose body marks password-protected
//   content are never written.
// - /uploads/ media: **only** when the app marked the URL public
//   (love_cache=public) *and* the response itself is attested public by the
//   server (X-Love-Media-Cache: public); everything else is never cached.
//   A cached copy is not served blindly: online hits are revalidated against
//   the server first (see servePublicMedia), so tightening an article's
//   visibility takes the stale copy down on the next use instead of after a
//   reinstall. Only an unreachable server falls back to the copy.
// - A response whose body is protected purges its own stale copies (JSON +
//   /uploads/ refs it mentions) and fences the resource against in-flight writes.
// - Everything else (writes, auth, listen, admin, push, cross-origin):
//   network only (never cache).
self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  if (url.origin !== APP_ORIGIN) return;

  // Whitelisted read-only API: network-first with offline fallback.
  if (url.pathname.startsWith("/api/") || url.pathname.startsWith("/v1/")) {
    if (!isCacheableApiRequest(req, url)) return;
    // 没有账号标记 = 拿不到属于当前会话的缓存条目，也可能把响应留给下一个用户：
    // 这种请求完全不拦截，走浏览器默认的网络路径。
    if (!url.searchParams.get(SESSION_PARAM)) return;
    const epoch = cacheEpoch;
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res && res.status === 200) {
            event.waitUntil(cacheApiResponseUnlessProtected(req, res, epoch));
          }
          return res;
        })
        .catch(() => caches.match(req)),
    );
    return;
  }

  // Uploads (images): 默认**不缓存**。要落盘必须同时满足"应用按数据标记过公开"
  // 与"服务端在这条响应里自己声明匿名可访问"（§7.1）。私有/密码保护文章的图片
  // 既不进缓存，也不会被离线回退读出来（缓存键就带不上标记，天然对不上）。
  // 命中缓存也不直接返回：先回服务端复验，权限收紧后下一次使用就交不出旧图。
  if (url.pathname.startsWith("/uploads/")) {
    if (!isAppMarkedPublicMedia(url)) return;
    const epoch = cacheEpoch;
    event.respondWith(servePublicMedia(req, event, epoch));
    return;
  }

  // Don't intercept WebSocket upgrades.
  if (url.pathname.startsWith("/ws/")) return;

  // Navigation requests: network-first with offline fallback.
  if (req.mode === "navigate") {
    event.respondWith(
      fetch(req)
        .then((res) => {
          const copy = res.clone();
          // 应用壳是公开资源，但落盘同样要挂在事件上：worker 若在 put 完成前退出，
          // 离线打开就会拿到一份没写全的壳。写失败不影响真实响应。
          event.waitUntil(
            caches.open(CACHE_NAME).then((cache) => cache.put(req, copy)).catch(() => {}),
          );
          return res;
        })
        .catch(() => caches.match(req).then((cached) => cached || caches.match("/index.html"))),
    );
    return;
  }

  // Static assets: stale-while-revalidate.
  event.respondWith(
    caches.match(req).then((cached) => {
      const fetchPromise = fetch(req)
        .then((res) => {
          if (res && res.status === 200) {
            const copy = res.clone();
            return caches.open(CACHE_NAME).then((cache) => cache.put(req, copy)).then(() => res);
          }
          return res;
        })
        .catch(() => cached);
      if (!cached) return fetchPromise;
      // 命中缓存时后台刷新不能"发射后不管"：把刷新（含落盘）挂在事件上，
      // 否则响应交付后 worker 随时可能被回收，缓存永远停在旧版本。
      event.waitUntil(fetchPromise.catch(() => {}));
      return cached;
    }),
  );
});

// ── Push notifications ────────────────────────────────────────────
self.addEventListener("push", (event) => {
  let payload = {};
  try {
    payload = event.data ? event.data.json() : {};
  } catch {
    payload = { title: "恋爱记", body: event.data ? event.data.text() : "" };
  }

  const title = payload.title || "恋爱记";
  const options = {
    body: payload.body || "",
    icon: "/icons/icon.svg",
    badge: "/icons/icon.svg",
    tag: payload.nid || payload.type || "love-node-notification",
    data: {
      nid: payload.nid || null,
      link: payload.link || "/notifications"
    }
  };
  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const nid = event.notification?.data?.nid || null;
  const link = event.notification?.data?.link || "/notifications";
  const targetUrl = withNotificationId(link, nid);

  event.waitUntil(
    (async () => {
      const clientsList = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
      for (const client of clientsList) {
        try {
          const url = new URL(client.url);
          if (url.origin !== APP_ORIGIN) {
            continue;
          }
          await client.focus();
          if ("navigate" in client) {
            await client.navigate(targetUrl);
          }
          client.postMessage({ type: "notification-click", nid, link });
          return;
        } catch {
          // Fall through to opening a fresh window.
        }
      }

      const opened = await self.clients.openWindow(targetUrl);
      if (opened) {
        opened.postMessage({ type: "notification-click", nid, link });
      }
    })()
  );
});
