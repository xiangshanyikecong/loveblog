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

import { describe, expect, it } from "vitest";

import enUS from "./en-US.json";
import { t } from "./index";
import jaJP from "./ja-JP.json";
import zhCN from "./zh-CN.json";

// 与 lib/offline/outbox.js 的 QUEUEABLE 映射保持一致的操作标签。
const OUTBOX_KINDS = [
  "article.create",
  "article.update",
  "article.delete",
  "moment.create",
  "moment.delete",
  "moment.comment",
  "checkin.create",
];

const LOCALES = { "zh-CN": zhCN, "en-US": enUS, "ja-JP": jaJP };

// ja-JP 曾长期缺 132 个键（adminStorage / securityCenter / listenLibrary /
// cottageAnnualReport / cottageMemories / loginTotp 六段整体未译），界面只能回退到
// zh-CN。补齐后把断言从「仅本分支拥有的分组」升级为整份文件的全量对齐：任何一份
// 语言包新增或漏删 key、漏掉插值占位符，都会在这里失败，而不是等用户看到回退文案。
const LOCALE_CODES = ["zh-CN", "en-US", "ja-JP"];

function flattenPaths(node, prefix = "", acc = []) {
  if (node && typeof node === "object" && !Array.isArray(node)) {
    for (const [key, value] of Object.entries(node)) {
      flattenPaths(value, prefix ? `${prefix}.${key}` : key, acc);
    }
  } else {
    acc.push(prefix);
  }
  return acc;
}

function collectDottedKeys(node, path = "", acc = []) {
  if (node && typeof node === "object" && !Array.isArray(node)) {
    for (const [key, value] of Object.entries(node)) {
      const next = path ? `${path}.${key}` : key;
      if (key.includes(".")) acc.push(next);
      collectDottedKeys(value, next, acc);
    }
  }
  return acc;
}

function flattenValues(node, prefix = "", acc = {}) {
  if (node && typeof node === "object" && !Array.isArray(node)) {
    for (const [key, value] of Object.entries(node)) {
      flattenValues(value, prefix ? `${prefix}.${key}` : key, acc);
    }
  } else {
    acc[prefix] = node;
  }
  return acc;
}

// 提取 "{count}" 这类插值占位符。漏掉占位符会让界面显示残缺句子，
// 而 key 对齐的用例看不出来。
function placeholders(value) {
  return String(value).match(/\{[a-zA-Z0-9_]+\}/g)?.sort().join(",") ?? "";
}

describe("locale message files", () => {
  it("keeps identical key paths across zh-CN, en-US and ja-JP", () => {
    const reference = flattenPaths(zhCN).sort();
    expect(reference.length).toBeGreaterThan(2000);
    for (const code of LOCALE_CODES) {
      expect(flattenPaths(LOCALES[code]).sort(), code).toEqual(reference);
    }
  });

  it("never leaves an empty message value", () => {
    for (const code of LOCALE_CODES) {
      const blank = Object.entries(flattenValues(LOCALES[code]))
        .filter(([, value]) => typeof value !== "string" || value.trim() === "")
        .map(([path]) => path);
      expect(blank, code).toEqual([]);
    }
  });

  it("keeps the same interpolation placeholders for every key", () => {
    const reference = Object.fromEntries(
      Object.entries(flattenValues(zhCN)).map(([path, value]) => [path, placeholders(value)]),
    );
    for (const code of LOCALE_CODES) {
      const drifted = Object.entries(flattenValues(LOCALES[code]))
        .filter(([path, value]) => reference[path] !== undefined && placeholders(value) !== reference[path])
        .map(([path]) => path);
      expect(drifted, code).toEqual([]);
    }
  });

  it("never stores literal dots in message keys (vue-i18n resolves dot paths)", () => {
    for (const [code, messages] of Object.entries(LOCALES)) {
      expect(collectDottedKeys(messages), code).toEqual([]);
    }
  });

  it("resolves offline operation labels through the nested message tree", () => {
    for (const kind of OUTBOX_KINDS) {
      const label = t(`offline.kind.${kind}`);
      expect(label, `offline.kind.${kind}`).not.toBe(`offline.kind.${kind}`);
      expect(label.length).toBeGreaterThan(0);
    }
  });
});
