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
// 这里用三条纯文本判据把这类问题钉住，判据本身不依赖解析器。
const SRC = fileURLToPath(new URL(".", import.meta.url));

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

describe("design token usage", () => {
  it("scans something", () => {
    expect(FILES.length).toBeGreaterThan(20);
  });

  it("never leaves a color function with an empty alpha slot", () => {
    const hits = [];
    forEachDeclaration((line, file, no) => {
      if (/\b(?:rgb|hsl)a?\((?:[^()]|\([^()]*\))*\/\s*\)/.test(line)) hits.push(`${file}:${no}: ${line.trim()}`);
    });
    expect(hits).toEqual([]);
  });

  it("never mixes comma and space separators inside a color function", () => {
    const hits = [];
    forEachDeclaration((line, file, no) => {
      if (/\b(?:rgb|hsl)a?\(\s*\d+\s+\d+\s*,/.test(line)) hits.push(`${file}:${no}: ${line.trim()}`);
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
