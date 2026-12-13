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
import { countCodePoints, parseError } from "./helpers";

describe("parseError", () => {
  it("returns a translated notice for writes queued into the offline outbox", () => {
    const error = new Error("queued");
    error.name = "OutboxQueuedError";

    const message = parseError(error);

    // Must resolve to a real message instead of echoing the key path.
    expect(message).toBe(zhCN.errors.outboxQueued);
    expect(message).not.toBe("errors.outboxQueued");
  });

  it("defines errors.outboxQueued in every locale with identical key paths", () => {
    expect(typeof zhCN.errors.outboxQueued).toBe("string");
    expect(typeof enUS.errors.outboxQueued).toBe("string");
    expect(typeof jaJP.errors.outboxQueued).toBe("string");
  });
});

describe("countCodePoints", () => {
  // 客户端的提交前检查必须和服务端 pydantic `max_length` 用同一把尺子。Python 的
  // `len(str)` 数码点，`String.prototype.length` 数 UTF-16 码元，两者只在非 BMP 字符
  // 上分叉：emoji 一个码点对两个码元。
  const MAX_TEXT_LENGTH = 4000;
  const EMOJI = "😀"; // U+1F600：1 个码点、2 个码元

  it("counts a non-BMP character as one, the way the server does", () => {
    expect(EMOJI.length).toBe(2); // 码元视角：这份正文"看起来"已经占用两位
    expect(countCodePoints(EMOJI)).toBe(1);
    expect(countCodePoints("😍🚀🏳️‍🌈")).toBe(6); // 3+1+2：旗帜是码点序列，不是单个字符
  });

  it("accepts the body the server accepts after a draft is adopted", () => {
    // 接管/迁移会把两份正文拼起来直接赋值：2000 个 emoji 换行再加一个 `a`。
    const text = EMOJI.repeat(2000) + "\na";
    expect(text.length).toBeGreaterThan(MAX_TEXT_LENGTH); // 码元计数会误拦
    expect(countCodePoints(text)).toBe(2002);
    expect(countCodePoints(text)).toBeLessThanOrEqual(MAX_TEXT_LENGTH);
  });

  it("still rejects a body that is really over the limit", () => {
    expect(countCodePoints(EMOJI.repeat(MAX_TEXT_LENGTH))).toBe(MAX_TEXT_LENGTH);
    expect(countCodePoints(EMOJI.repeat(MAX_TEXT_LENGTH + 1))).toBeGreaterThan(MAX_TEXT_LENGTH);
    expect(countCodePoints("a".repeat(MAX_TEXT_LENGTH + 1))).toBeGreaterThan(MAX_TEXT_LENGTH);
  });

  it("agrees with String#length for plain BMP text", () => {
    const text = "今天also混着写";
    expect(countCodePoints(text)).toBe(text.length);
  });

  it("treats a lone surrogate as one character, like Python does", () => {
    const lone = "\ud83d"; // 半个代理对：无法组成 emoji，但仍是一个码点
    expect(countCodePoints(lone)).toBe(1);
  });

  it("counts empty and missing values as zero", () => {
    expect(countCodePoints("")).toBe(0);
    expect(countCodePoints(null)).toBe(0);
    expect(countCodePoints(undefined)).toBe(0);
  });
});
