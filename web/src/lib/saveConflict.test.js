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

import enUS from "../locales/en-US.json";
import jaJP from "../locales/ja-JP.json";
import zhCN from "../locales/zh-CN.json";
import { CONFLICT_OUTCOME, decideConflictOutcome } from "./saveConflict";

// decideConflictOutcome 返回的是文案 key，不是文案本身。key 写错只有运行时才看得见，
// 所以这里按三份语言包各查一遍。
const MESSAGE_KEYS = [
  "conflictStaleRetry",
  "reloadStaleAborted",
  "reloadAborted",
  "conflictCancelled",
];

describe("decideConflictOutcome", () => {
  it("refuses to hand back a version when the editor identity has gone stale", () => {
    for (const choice of ["overwrite", "reload"]) {
      const outcome = decideConflictOutcome({ choice, stillCurrent: false, currentVersion: 42 });
      expect(outcome.kind, choice).toBe(CONFLICT_OUTCOME.STALE);
      expect(outcome, choice).not.toHaveProperty("version");
    }
  });

  it("passes the server version through only for a current overwrite", () => {
    expect(decideConflictOutcome({ choice: "overwrite", stillCurrent: true, currentVersion: 42 }))
      .toEqual({ kind: CONFLICT_OUTCOME.OVERWRITE, version: 42 });
    // 服务端没给版本号时不能伪造一个：调用方要靠 falsy 判断跳过 baseVersion 改写。
    expect(decideConflictOutcome({ choice: "overwrite", stillCurrent: true, currentVersion: undefined }))
      .toEqual({ kind: CONFLICT_OUTCOME.OVERWRITE, version: null });
  });

  it("never tells a stale reload that content was reloaded", () => {
    const stale = decideConflictOutcome({ choice: "reload", stillCurrent: false });
    const fresh = decideConflictOutcome({ choice: "reload", stillCurrent: true });
    expect(stale.messageKey).toBe("articleEditor.reloadStaleAborted");
    expect(fresh.messageKey).toBe("articleEditor.reloadAborted");
    expect(stale.messageKey).not.toBe(fresh.messageKey);
  });

  it("treats a dismissed dialog as a cancel instead of defaulting to an action", () => {
    for (const choice of [null, undefined, ""]) {
      const outcome = decideConflictOutcome({ choice, stillCurrent: true, currentVersion: 7 });
      expect(outcome.kind, String(choice)).toBe(CONFLICT_OUTCOME.CANCEL);
      expect(outcome, String(choice)).not.toHaveProperty("version");
    }
    expect(decideConflictOutcome({})).toMatchObject({ kind: CONFLICT_OUTCOME.CANCEL });
  });

  it("keeps the server message for a cancel and falls back when it is empty", () => {
    expect(decideConflictOutcome({ choice: null, serverMessage: "someone else saved" }))
      .toMatchObject({ kind: CONFLICT_OUTCOME.CANCEL, message: "someone else saved" });
    expect(decideConflictOutcome({ choice: null, serverMessage: "" }).message).toBeNull();
  });

  it("names message keys that exist in all three locales", () => {
    for (const [code, bundle] of [["zh-CN", zhCN], ["en-US", enUS], ["ja-JP", jaJP]]) {
      for (const leaf of MESSAGE_KEYS) {
        expect(bundle.articleEditor?.[leaf], `${code} articleEditor.${leaf}`).toBeTypeOf("string");
        expect(bundle.articleEditor[leaf].trim(), `${code} articleEditor.${leaf}`).not.toBe("");
      }
    }
  });
});
