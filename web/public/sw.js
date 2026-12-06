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
const RUNTIME_CACHE_NAME = "love-node-runtime-v3";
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

/** 响应体里是否含密码保护/加密内容（逐资源判，命中一条即整份视为受保护）。 */
function isProtectedContentPayload(value, depth = 0) {
  if (!value || typeof value !== "object" || depth > 6) return false;
  if (Array.isArray(value)) {
    return value.some((entry) => isProtectedContentPayload(entry, depth + 1));
  }
  if (value.requires_password === true || value.is_encrypted === true) return true;
  if (isProtectedVisibilityValue(value.visibility)) return true;
  return Object.values(value).some((entry) => isProtectedContentPayload(entry, depth + 1));
}

/** 媒体是否由应用显式标记为公开可缓存（标记来自数据，不来自请求头）。 */
function isAppMarkedPublicMedia(url) {
  return url.searchParams.get(PUBLIC_ASSET_CACHE_PARAM) === "public";
}

function isImagePathResponse(res) {
  const type = res?.headers?.get("content-type") || "";
  return type.startsWith("image/");
}

async function putRuntimeCache(req, res, epoch = cacheEpoch) {
  if (epoch !== cacheEpoch) return;
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  // caches.open 期间可能刚好登出：再核对一次，避免把缓存重新建回来。
  if (epoch !== cacheEpoch) return;
  await cache.put(req, res.clone());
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
      if (isProtectedContentPayload(payload)) return;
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
self.addEventListener("message", (event) => {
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

// ── Offline caching strategy ──────────────────────────────────────
// - Navigation requests: network-first, fall back to cached shell.
// - Same-origin static assets: stale-while-revalidate.
// - Whitelisted read-only API calls (dashboard/timeline/articles/albums/
//   checkins): network-first, fall back to the last successful JSON copy.
//   Only requests the app marked with love_uid are intercepted, so entries are
//   partitioned per account; responses whose body marks password-protected
//   content are never written.
// - /uploads/ media: cache-first (bounded) **only** when the app itself
//   marked the URL public (love_cache=public); everything else is never cached.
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

  // Uploads (images): 默认**不缓存**。只有应用按数据（visibility === "public"）
  // 显式标记过公开的图片才走 cache-first；私有/密码保护文章的图片既不进缓存，
  // 也不会被离线回退读出来（缓存键就带不上标记，天然对不上）。
  if (url.pathname.startsWith("/uploads/")) {
    if (!isAppMarkedPublicMedia(url)) return;
    const epoch = cacheEpoch;
    event.respondWith(
      caches.match(req).then((cached) => {
        if (cached) return cached;
        return fetch(req).then((res) => {
          if (res && res.status === 200 && isImagePathResponse(res)) {
            event.waitUntil(putRuntimeCache(req, res, epoch).catch(() => {}));
          }
          return res;
        });
      }),
    );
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
