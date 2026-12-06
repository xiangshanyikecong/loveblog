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

// 离线能力的唯一 IndexedDB 入口（设计见 docs/design/WEB_OFFLINE_WEAK_NETWORK_DESIGN.md）。
//
// v1 一次性创建全部对象仓库，后续阶段新增使用方时无需再迁移：
// - drafts:    P0 写作草稿（keyPath: key）
// - outbox:    P1 离线写入队列（keyPath: id, autoIncrement）
// - snapshots: P2 只读快照（keyPath: key）
// - meta:      杂项游标/计数，以及「本地句柄 → 服务端资源 id」映射
//
// 隐私边界（同一设计文档 §8）：本库绝不写入「一起听」（R8.4 永不持久化）、
// 密码保护内容、聊天 E2EE 明文/密钥信封。登出时由 wipeOfflineData() 清库。

import { openDB } from "idb";

export const OFFLINE_DB_NAME = "love-offline";
export const OFFLINE_DB_VERSION = 1;

let dbPromise = null;

/**
 * 当前账号标识（`stores/auth.js` 在 `GET /v1/auth/me` 成功后写入、登出即删）。
 *
 * 草稿键与快照键都要拼上它（设计文档 §4.2）：IndexedDB 是**整台浏览器共享**的，
 * 不带账号段的记录会在换账号后被下一个人读到。取不到 uid 时返回 null，调用方
 * 按「身份未知」处理——宁可这次不落盘，也不能把内容记到不明的人名下。
 */
export function currentAccountUid() {
  try {
    return globalThis.localStorage?.getItem("love_uid") || null;
  } catch {
    return null;
  }
}

function getDb() {
  // SSR / 隐私模式兜底：没有 indexedDB 时所有上层调用静默 no-op。
  if (typeof indexedDB === "undefined") return Promise.resolve(null);
  if (!dbPromise) {
    dbPromise = openDB(OFFLINE_DB_NAME, OFFLINE_DB_VERSION, {
      upgrade(db) {
        if (!db.objectStoreNames.contains("drafts")) {
          db.createObjectStore("drafts", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("outbox")) {
          const outbox = db.createObjectStore("outbox", { keyPath: "id", autoIncrement: true });
          outbox.createIndex("status", "status");
        }
        if (!db.objectStoreNames.contains("snapshots")) {
          db.createObjectStore("snapshots", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("meta")) {
          db.createObjectStore("meta", { keyPath: "key" });
        }
      },
    }).catch(() => {
      // 存储被禁用（如 Safari 无痕模式的旧策略）时退化为不可用，不阻塞应用。
      dbPromise = null;
      return null;
    });
  }
  return dbPromise;
}

/** 供上层模块按 store 名直接访问；不可用时 resolve 为 null。 */
export async function offlineStore(storeName, mode = "readwrite") {
  const db = await getDb();
  if (!db) return null;
  return db.transaction(storeName, mode).objectStore(storeName);
}

// ---- 本地句柄 → 服务端资源 id 的映射（meta 仓库）----
//
// 离线创建的写入在重放成功后才拿到服务端 id（幂等冲突时也由服务端直接告知）。
// 没有这张表，编辑器和队列里后续的写操作会一直用"本地占位"再 POST 一份，
// 结果就是同一篇内容重复入库。key 形如 `idmap:article:uid:<love_uid>:new`，
// 与草稿键同构，便于人工排查。
//
// **键里必须带账号段**：这张表决定"这次本地创作最终落在服务端的哪篇文章"。
// A 离线写了篇新文章、映射还没被消费就换账号，若 B 打开编辑器命中 A 的映射，
// B 的后续保存会被改写成 PUT /v1/articles/<A 的文章>——直接改到别人名下。

const UID_SEGMENT = "uid:";

function idMappingKey(kind, localId, uid = currentAccountUid()) {
  if (!uid) return null;
  return `idmap:${kind}:${UID_SEGMENT}${uid}:${localId}`;
}

/** 记录一条映射；localId/serverId 缺任一、或账号身份未知都视为无效写入（false）。 */
export async function rememberIdMapping(kind, localId, serverId, extra = {}) {
  if (!kind || !localId || !serverId) return false;
  const key = idMappingKey(kind, localId);
  if (!key) return false;
  const store = await offlineStore("meta");
  if (!store) return false;
  try {
    await store.put({
      key,
      kind,
      localId,
      serverId,
      ownerUid: currentAccountUid(),
      // 创建响应带回的服务端版本：后续更新要用它当 If-Match（§5.2），
      // 没有它就只能退到「未知基准」冲突流程，不能裸 PUT。
      serverVersion: extra.serverVersion ?? null,
      updatedAt: Date.now(),
    });
    return true;
  } catch {
    return false;
  }
}

/** 查本地句柄对应的服务端 id；没有映射、账号未知或存储不可用时返回 null。 */
export async function lookupIdMapping(kind, localId) {
  const record = await lookupIdMappingRecord(kind, localId);
  return record?.serverId ?? null;
}

/** 同上，但返回整条记录（带 serverVersion），供队列改写给 If-Match 用。 */
export async function lookupIdMappingRecord(kind, localId) {
  if (!kind || !localId) return null;
  const key = idMappingKey(kind, localId);
  if (!key) return null;
  const store = await offlineStore("meta", "readonly");
  if (!store) return null;
  try {
    const record = await store.get(key);
    // 键里的账号段与记录里的 ownerUid 必须同源（与 drafts.js 同一道校验）。
    if (record && record.ownerUid && record.ownerUid !== currentAccountUid()) return null;
    return record || null;
  } catch {
    return null;
  }
}

/** 删除映射（本地句柄已被服务端 id 取代、不再需要重定向时）。 */
export async function forgetIdMapping(kind, localId) {
  if (!kind || !localId) return false;
  const key = idMappingKey(kind, localId);
  if (!key) return false;
  const store = await offlineStore("meta");
  if (!store) return false;
  try {
    await store.delete(key);
    return true;
  } catch {
    return false;
  }
}

/**
 * 在**同一个 readwrite 事务**里对一条记录做"读—改—写"。
 *
 * 为什么要收口成一个函数：跨标签页的认领（写队列的派发租约，设计文档 §6.2）必须
 * "读到的是别人的租约 → 就不写"，而 `offlineStore()` 每次调用开一个新事务，
 * `get` 与 `put` 分属两个事务时，另一个标签页完全可能挤在中间把记录改掉——两个
 * 标签页都"确认没人在用"，然后同一条队列项被发出去两次。
 *
 * `mutate(record)` 拿到当前记录（不存在时为 null），返回值决定动作：
 * - 对象 → 写入这条记录；
 * - `false` → **什么都不写**（认领失败，事务空提交）；
 * - `null` / `undefined` → 删除该记录。
 * `mutate` 必须是同步函数：里面一旦 `await` 了非 IndexedDB 的异步操作，浏览器可能
 * 已经把这个自动提交事务关掉。
 */
export async function updateRecord(storeName, key, mutate) {
  const db = await getDb();
  if (!db) return { ok: false, record: null };
  try {
    const tx = db.transaction(storeName, "readwrite");
    const store = tx.objectStore(storeName);
    const current = await store.get(key);
    const next = mutate(current === undefined ? null : current);
    if (next === false) {
      await tx.done;
      return { ok: true, claimed: false, record: null };
    }
    if (next === null || next === undefined) {
      await store.delete(key);
      await tx.done;
      return { ok: true, claimed: true, record: null };
    }
    await store.put(next);
    await tx.done;
    return { ok: true, claimed: true, record: next };
  } catch {
    return { ok: false, record: null };
  }
}

/** 仅测试用：丢弃缓存的连接，让下一次访问按当前 IndexedDB 工厂重开。 */
export async function resetOfflineDbForTests() {
  if (dbPromise) {
    const db = await dbPromise.catch(() => null);
    db?.close?.();
  }
  dbPromise = null;
}

/** 登出时清空全部离线数据（共享电脑场景）。 */
export async function wipeOfflineData() {
  const db = await getDb();
  if (!db) return;
  await Promise.all(
    ["drafts", "outbox", "snapshots", "meta"].map(async (name) => {
      try {
        await db.clear(name);
      } catch {
        // 清理失败不影响登出流程。
      }
    }),
  );
}
