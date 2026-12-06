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

import { offlineStore } from "./db";

const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000; // 快照最长保留 7 天

/** 服务端可见性枚举里唯一表示「需要密码才能看」的值。 */
const PROTECTED_VISIBILITY = "password_protected";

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
 * 保存一份快照。返回是否成功（存储不可用/被禁用时 false，调用方忽略）。
 *
 * 受保护内容拒写，并顺手删掉同一 key 的旧快照——文章改成密码保护后，本机
 * 之前存的明文副本不能继续留在离线库里。
 */
export async function saveSnapshot(key, payload) {
  const store = await offlineStore("snapshots");
  if (!store || payload === undefined) return false;
  if (isProtectedContentPayload(payload)) {
    await deleteSnapshot(key);
    return false;
  }
  try {
    await store.put({ key, payload, fetchedAt: Date.now() });
    return true;
  } catch {
    return false;
  }
}

/**
 * 读取最近一份快照；超过保留期视为不存在。无快照时返回 null。
 */
export async function loadSnapshot(key) {
  const store = await offlineStore("snapshots", "readonly");
  if (!store) return null;
  try {
    const record = await store.get(key);
    if (!record) return null;
    if (Date.now() - record.fetchedAt > MAX_AGE_MS) return null;
    return { payload: record.payload, fetchedAt: record.fetchedAt };
  } catch {
    return null;
  }
}

export async function deleteSnapshot(key) {
  const store = await offlineStore("snapshots");
  if (!store) return;
  try {
    await store.delete(key);
  } catch {
    // 清理失败不影响主流程。
  }
}
