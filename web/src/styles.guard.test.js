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

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

import { describe, expect, it } from "vitest";

// stylelint 的 declaration-property-value-no-unknown 会跳过含 var() 的值，
// 所以 `rgb(var(--brand-rgb) / )` 这种把透明度弄丢的写法能一路通过 lint，
// 到了浏览器里整条声明按无效值丢掉：卡片背景、聚焦环、投影会静默消失。
// 这里用几条纯文本判据把这类问题钉住，判据本身不依赖解析器。
const SRC = fileURLToPath(new URL(".", import.meta.url));

// 判据本体：写成模块级的具名常量，仓库扫描和下面的固定用例走同一份代码，
// 这样「该拦的拦、该放的放」能被长期钉住，而不是靠一次性反向注入自证有效。
const EMPTY_ALPHA = /\b(?:rgb|hsl)a?\((?:[^()]|\([^()]*\))*\/\s*\)/;
const MIXED_SEPARATOR = /\b(?:rgb|hsl)a?\(\s*\d+\s+\d+\s*,/;
const VAR_IN_LEGACY_COMMA = /\b(?:rgb|hsl)a?\(\s*var\(\s*(--[a-z0-9-]+)\s*\)\s*,/g;
const COMMA_CHANNELS = /(--[a-z][a-z0-9-]*)\s*:\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*[;}]/g;
const SPACE_CHANNELS = /(--[a-z][a-z0-9-]*)\s*:\s*\d{1,3}\s+\d{1,3}\s+\d{1,3}\s*[;}]/g;

// 把自定义属性塞进旧式逗号颜色函数里，展开后基本一定是无效值：
//   rgba(var(--brand-rgb), 0.2) → rgba(201 87 126, 0.2)   通道是空格分隔，无效
//   rgba(var(--brand), 0.2)     → rgba(#c9577e, 0.2)      十六进制不能当通道，无效
// 浏览器丢掉整条声明，stylelint 因为值里有 var() 又跳过取值检查，于是这类问题能
// 一路绿到线上。唯一合法的形态是令牌自己存了逗号通道（--x: 201, 87, 126），
// 所以先按定义值把这种令牌认出来，其余一律拦下。
function channelTokens(css, acc = { comma: new Set(), space: new Set() }) {
  for (const m of css.matchAll(COMMA_CHANNELS)) acc.comma.add(m[1]);
  for (const m of css.matchAll(SPACE_CHANNELS)) acc.space.add(m[1]);
  return acc;
}

// 返回这一行里所有「不该进逗号函数」的令牌名。
function legacyCommaHits(line, commaChannelVars = new Set()) {
  return [...line.matchAll(VAR_IN_LEGACY_COMMA)].map((m) => m[1]).filter((v) => !commaChannelVars.has(v));
}

function sourceFiles(dir, acc = []) {
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) {
      sourceFiles(full, acc);
      continue;
    }
    if (/\.(css|vue)$/.test(name)) acc.push(full);
  }
  return acc;
}

const FILES = sourceFiles(SRC);

function label(file) {
  return relative(SRC, file).split(sep).join("/");
}

// 只取 <style> 块里的内容，避免把脚本里的字符串当成样式扫。
function styleBlocks(text, file) {
  if (!file.endsWith(".vue")) return [text];
  return [...text.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)].map((m) => m[1]);
}

function forEachDeclaration(run) {
  for (const file of FILES) {
    const text = readFileSync(file, "utf8");
    for (const block of styleBlocks(text, file)) {
      const offset = text.indexOf(block);
      block.split("\n").forEach((line, i) => {
        run(line, label(file), (offset >= 0 ? text.slice(0, offset).split("\n").length : 1) + i);
      });
    }
  }
}

function allStyleText() {
  return FILES.map((file) => readFileSync(file, "utf8")).join("\n");
}

describe("design token guards", () => {
  // 判据自己的固定用例。仓库扫描全绿只能证明「此刻没有违规」，证明不了判据
  // 还有效；正则一旦写坏，这里先红。
  it("blocks legacy comma syntax around a channel variable and allows the modern form", () => {
    // 拦截：空格通道令牌 + 逗号 alpha
    expect(legacyCommaHits("  color: rgba(var(--brand-rgb), 0.2);")).toEqual(["--brand-rgb"]);
    // 拦截：十六进制令牌当通道用
    expect(legacyCommaHits("  color: rgba(var(--brand), 0.2);")).toEqual(["--brand"]);
    // 拦截：一条声明里两处
    expect(legacyCommaHits("  border: 1px solid rgba(var(--mint-rgb), 0.3); box-shadow: 0 0 0 2px rgba(var(--brand-rgb), 0.2);"))
      .toEqual(["--mint-rgb", "--brand-rgb"]);
    // 放行：现代的斜杠 alpha
    expect(legacyCommaHits("  color: rgb(var(--brand-rgb) / 0.2);")).toEqual([]);
    expect(legacyCommaHits("  color: rgba(var(--brand-rgb)  , 0.2);")).toEqual(["--brand-rgb"]); // 空格不影响判定
    // 放行：令牌自己就是逗号通道（唯一合法形态）
    expect(legacyCommaHits("  color: rgba(var(--legacy-rgb), 0.2);", new Set(["--legacy-rgb"]))).toEqual([]);
    // 通道令牌的识别本身也要对，否则白名单会变成空集而误放行合法写法
    const tokens = channelTokens(":root { --legacy-rgb: 1, 2, 3; --brand-rgb: 201 87 126; }");
    expect([...tokens.comma]).toEqual(["--legacy-rgb"]);
    expect([...tokens.space]).toEqual(["--brand-rgb"]);
  });

  it("catches an empty alpha slot and mixed separators", () => {
    expect(EMPTY_ALPHA.test("  background: rgb(var(--brand-rgb) / );")).toBe(true);
    expect(EMPTY_ALPHA.test("  background: rgb(var(--brand-rgb) /)")).toBe(true);
    expect(EMPTY_ALPHA.test("  background: rgb(var(--brand-rgb) / 0.2);")).toBe(false);
    expect(EMPTY_ALPHA.test("  background: rgb(201 87 126);")).toBe(false);
    expect(MIXED_SEPARATOR.test("  color: rgb(99 102, 241 / 0.16);")).toBe(true);
    expect(MIXED_SEPARATOR.test("  color: rgb(99 102 241 / 0.16);")).toBe(false);
  });

  it("scans something", () => {
    expect(FILES.length).toBeGreaterThan(20);
  });

  it("never leaves a color function with an empty alpha slot", () => {
    const hits = [];
    forEachDeclaration((line, file, no) => {
      if (EMPTY_ALPHA.test(line)) hits.push(`${file}:${no}: ${line.trim()}`);
    });
    expect(hits).toEqual([]);
  });

  it("never mixes comma and space separators inside a color function", () => {
    const hits = [];
    forEachDeclaration((line, file, no) => {
      if (MIXED_SEPARATOR.test(line)) hits.push(`${file}:${no}: ${line.trim()}`);
    });
    expect(hits).toEqual([]);
  });

  it("never expands a custom property into legacy comma color syntax", () => {
    const { comma, space } = channelTokens(allStyleText());
    // 判据自身要有牙齿：认不出通道令牌说明正则失效，而不是代码干净。
    expect(space.has("--brand-rgb")).toBe(true);
    expect(space.has("--mint-rgb")).toBe(true);

    const hits = [];
    forEachDeclaration((line, file, no) => {
      for (const token of legacyCommaHits(line, comma)) hits.push(`${file}:${no}: ${token}`);
    });
    expect(hits).toEqual([]);
  });

  it("only references custom properties that are actually defined", () => {
    const defined = new Set();
    const used = [];
    for (const file of FILES) {
      const text = readFileSync(file, "utf8");
      for (const m of text.matchAll(/(--[a-z][a-z0-9-]*)\s*:/g)) defined.add(m[1]);
      for (const m of text.matchAll(/setProperty\(\s*["'](--[a-z][a-z0-9-]*)/g)) defined.add(m[1]);
    }
    for (const file of FILES) {
      const text = readFileSync(file, "utf8");
      for (const block of styleBlocks(text, file)) {
        const offset = text.indexOf(block);
        block.split("\n").forEach((line, i) => {
          for (const m of line.matchAll(/var\(\s*(--[a-z][a-z0-9-]*)\s*([,)])/g)) {
            if (!defined.has(m[1])) {
              used.push(
                `${label(file)}:${(offset >= 0 ? text.slice(0, offset).split("\n").length : 1) + i}: ${m[1]}${m[2] === "," ? " (只有兜底值在生效)" : " (无定义)"}`
              );
            }
          }
        });
      }
    }
    expect(used).toEqual([]);
  });
});
