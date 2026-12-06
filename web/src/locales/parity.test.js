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

// 本分支改动涉及的文案分组。其余分组（如 ja-JP 的 adminStorage /
// securityCenter 等）存在历史缺口，不在本 PR 范围内，此处不做断言。
const OWNED_SECTIONS = ["offline", "errors", "pwa", "cottageChat"];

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

describe("locale message files", () => {
  it("keeps identical key paths across zh-CN, en-US and ja-JP in owned sections", () => {
    for (const section of OWNED_SECTIONS) {
      const zh = flattenPaths(zhCN[section]).sort();
      expect(flattenPaths(enUS[section]).sort(), `${section} (en-US)`).toEqual(zh);
      expect(flattenPaths(jaJP[section]).sort(), `${section} (ja-JP)`).toEqual(zh);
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
