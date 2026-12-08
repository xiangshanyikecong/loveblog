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
// 通道字面量：逗号与空格两种分隔都要认（CONTRIBUTING 推荐的半透明写法是空格形式）。
// 分隔符用 \s 类，允许 `rgb(` 与通道值之间换行——判据要在整段样式块上匹配，见 channelLiteralHits。
const CHANNEL_LITERAL = /\brgba?\(\s*(\d{1,3})(?:\s*,\s*|\s+)(\d{1,3})(?:\s*,\s*|\s+)(\d{1,3})\s*[,/)]/g;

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

// 返回一行里所有「不该进逗号函数」的令牌名。
function legacyCommaHits(line, commaChannelVars = new Set()) {
  return [...line.matchAll(VAR_IN_LEGACY_COMMA)].map((m) => m[1]).filter((v) => !commaChannelVars.has(v));
}

// 在整段样式文本里找「值已经令牌化」的通道字面量，返回 { line, key, token }。
// 不按行切：`rgb(` 与通道值之间、通道值彼此之间都能换行，逐行匹配会把整条漏掉——
// 漏掉的那条正好是「有人把令牌写回字面量」最可能的形态（长声明才需要折行）。
function channelLiteralHits(text, byChannels, channelNames, baseLine) {
  const hits = [];
  for (const m of text.matchAll(CHANNEL_LITERAL)) {
    const key = `${m[1]},${m[2]},${m[3]}`;
    const token = byChannels.get(key);
    if (token && channelNames.has(`${token}-rgb`)) {
      hits.push({ line: baseLine + text.slice(0, m.index).split("\n").length - 1, key, token });
    }
  }
  return hits;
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

// 只取样式块里的内容，避免把脚本里的字符串当成样式扫。
// 起始标签要锚在行首、闭合标签不锚：SFC 的样式块都顶格起写，脚本或注释里顺带提到一句起始
// 标签时，不锚行首就会从那句开始吞，把整段 <script setup> 当成 CSS 扫；而锚到闭合标签又会
// 漏掉「整个块写在同一行」的写法，漏掉的块等于没有判据。
function styleBlocks(text, file) {
  if (!file.endsWith(".vue")) return [text];
  return [...text.matchAll(/^[ \t]*<style[^>]*>([\s\S]*?)<\/style>/gm)].map((m) => m[1]);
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

// ---------------------------------------------------------------------------
// 状态色令牌。判据要用的「哪些值已经进了令牌」直接从 styles.css 的 :root 解析，
// 不在测试里再抄一份清单——抄的那份迟早和令牌漂移，漂移之后判据就成了摆设。
// ---------------------------------------------------------------------------
const STYLES_CSS = FILES.find((file) => label(file) === "styles.css");
const ROOT_BLOCK = /:root\s*\{([\s\S]*?)\}/;
const DECLARATION = /(--[a-z][a-z0-9-]*)\s*:\s*([^;{}]+?)\s*;/g;
const STATE_NAME = /^--(red|green|emerald|amber|danger|success|warning)(-[a-z0-9]+)*$/;
// :root 里的令牌定义行本身就是字面量，扫描时要按行放过。注意不能把 STATE_NAME.source
// 塞进新正则：它自带 ^ 与 $ 两个锚点，嵌进去之后内层的 ^ 永远对不上。
const STATE_DEF_LINE = /^\s*--(red|green|emerald|amber|danger|success|warning)(-[a-z0-9]+)*\s*:/;
const SIX_HEX = /^#[0-9a-fA-F]{6}$/;
const THREE_HEX = /^#[0-9a-fA-F]{3}$/;
const CHANNEL_TRIPLE = /^(\d{1,3})\s+(\d{1,3})\s+(\d{1,3})$/;

function expandHex(value) {
  if (SIX_HEX.test(value)) return value.toLowerCase();
  if (THREE_HEX.test(value)) return "#" + [...value.slice(1)].map((c) => c + c).join("").toLowerCase();
  return null;
}

// → { hexes: Map(令牌名 -> "#rrggbb"), channels: Map(令牌名 -> [r, g, b]) }
// 只收状态色族：中性色（#fff / #000）还有 117 处字面量没收口，现在就把判据铺到
// 全部令牌会让它当场变红，反而看不出真正拦住了什么。等中性色也进令牌，放宽
// STATE_NAME 即可。
function stateTokens(text) {
  const root = text.match(ROOT_BLOCK);
  if (!root) return { hexes: new Map(), channels: new Map() };
  const hexes = new Map();
  const channels = new Map();
  for (const [, name, raw] of root[1].matchAll(DECLARATION)) {
    if (!STATE_NAME.test(name)) continue;
    const hex = expandHex(raw);
    if (hex) hexes.set(name, hex);
    else if (CHANNEL_TRIPLE.test(raw)) channels.set(name, raw.match(CHANNEL_TRIPLE).slice(1).map(Number));
  }
  return { hexes, channels };
}

// 挑出所有「值已经等于某个状态色令牌」的十六进制与 rgb()/rgba() 字面量。
// :root 里的令牌定义本身就是字面量，那是唯一允许的地方，十六进制扫描按行跳过它们；
// 通道字面量交给 channelLiteralHits 在整块上匹配，能吃到跨行的写法。
// channelNames 决定哪些值允许有半透明写法：只有真的配了 -rgb 通道的令牌才拦通道
// 字面量，否则作者除了写 rgba() 没有别的出路，拦下来只会变成误报。
function findStateLiterals(pairs, channelNames = new Set()) {
  const byHex = new Map(pairs.map(([name, hex]) => [hex, name]));
  const byChannels = new Map(
    pairs.map(([name, hex]) => [
        `${parseInt(hex.slice(1, 3), 16)},${parseInt(hex.slice(3, 5), 16)},${parseInt(hex.slice(5, 7), 16)}`,
        name,
      ]),
  );
  const hits = [];
  for (const file of FILES) {
    const name = label(file);
    const text = readFileSync(file, "utf8");
    for (const block of styleBlocks(text, file)) {
      const offset = text.indexOf(block);
      const baseLine = offset >= 0 ? text.slice(0, offset).split("\n").length : 1;
      block.split("\n").forEach((line, i) => {
        if (name === "styles.css" && STATE_DEF_LINE.test(line)) return;
        for (const m of line.matchAll(/#[0-9a-fA-F]{3,6}\b/g)) {
          const hex = expandHex(m[0]);
          if (hex && byHex.has(hex)) hits.push(`${name}:${baseLine + i}: ${hex} 应写成 var(${byHex.get(hex)})`);
        }
      });
      // 通道字面量按整块匹配（可跨行），报的是函数起始那一行。
      for (const h of channelLiteralHits(block, byChannels, channelNames, baseLine)) {
        hits.push(`${name}:${h.line}: 通道值 ${h.key} 应写成 rgb(var(${h.token}-rgb) / α)`);
      }
    }
  }
  return hits;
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

  // 通道字面量要在整段样式块上匹配：`rgb(` 之后换行是长声明的正常折行写法，
  // 按行切会整条漏掉，而漏掉的偏偏是「把令牌写回字面量」最常见的那一类。
  it("finds channel literals across line breaks", () => {
    const byChannels = new Map([["239,68,68", "--red-500"]]);
    const twins = new Set(["--red-500-rgb"]);
    expect(channelLiteralHits("  color: rgb(239 68 68 / 0.14);\n", byChannels, twins, 10)).toEqual([
      { line: 10, key: "239,68,68", token: "--red-500" },
    ]);
    // 跨行命中，并报函数起始那一行（第 2 行 = 文件第 4 行）。
    const wrapped = "  box-shadow:\n    0 10px 20px rgb(\n      239 68 68 / 0.14\n    );\n";
    expect(channelLiteralHits(wrapped, byChannels, twins, 3)).toEqual([{ line: 4, key: "239,68,68", token: "--red-500" }]);
    // 没配 -rgb 孪生的令牌不报通道值，否则作者除了字面量没有别的出路。
    expect(channelLiteralHits("  color: rgb(239, 68, 68, 0.14);\n", byChannels, new Set(), 1)).toEqual([]);
  });

  // 判据读的「样式块」本身要先划对，否则下面每条判据扫的都是错的东西。
  it("treats only line-start <style> tags as style blocks", () => {
    const sfc = [
      "<script setup>",
      'const palette = ["#ef4444"]; // 注释里提到 <style> 不该把脚本段变成样式块',
      "</scr" + "ipt>",
      "<style scoped>",
      ".a { color: red }",
      "</style>",
    ].join("\n");
    const blocks = styleBlocks(sfc, "A.vue");
    expect(blocks.length).toBe(1);
    expect(blocks[0]).toContain(".a { color: red }");
    // 关键在这一条：脚本区里的色值不能进样式扫描，否则判据报的行列全是错的。
    expect(blocks[0]).not.toContain("#ef4444");
    // 闭合标签不锚行首：整块写在一行里也要被提出来，否则这块直接脱离所有判据。
    expect(styleBlocks("<template></template>\n<style scoped>.b { color: #ef4444 }</style>", "B.vue")).toEqual([
      ".b { color: #ef4444 }",
    ]);
    // .css 文件整份都是样式，不需要套块。
    expect(styleBlocks(".a { color: red }", "a.css")).toEqual([".a { color: red }"]);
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

  // 状态色收口进令牌之后，最容易被破掉的三件事：有人重新写回字面量、同一个值冒出
  // 第二个令牌名、改了 hex 忘了改配套的 -rgb 通道值。三条各配一个用例。
  it("never leaves a tokenized state color as a raw literal", () => {
    const { hexes, channels } = stateTokens(readFileSync(STYLES_CSS, "utf8"));
    // 判据要有牙齿：拿一个仓库里确实还在用字面量的颜色当假令牌，必须被挑出来。
    // #273932 就是 --shadow-soft 里那份 rgba(39, 57, 50, .07)。
    expect(findStateLiterals([["--fake-ink", "#273932"]], new Set(["--fake-ink-rgb"])).length).toBeGreaterThan(0);
    // 空格分隔的通道值也要拦住。判据只认逗号时，把 rgb(var(--x-rgb) / α) 手写成
    // 空格形式就完全查不出来——#f87171 在 FrontendHeartbeat.vue 里正是这么写的。
    const spaceHits = findStateLiterals([["--fake-coral", "#f87171"]], new Set(["--fake-coral-rgb"])).filter((h) =>
      h.includes("通道值")
    );
    expect(spaceHits.length).toBeGreaterThan(0);
    // 反过来：没配 -rgb 孪生的令牌不能报通道值，否则作者除了字面量没有别的出路，拦下来只是误报。
    expect(findStateLiterals([["--fake-coral", "#f87171"]]).filter((h) => h.includes("通道值"))).toEqual([]);
    // 三位缩写也要认得：#fff 与 #ffffff 是同一个值。
    expect(findStateLiterals([["--fake-white", "#ffffff"]]).length).toBeGreaterThan(0);
    expect(hexes.size).toBeGreaterThan(20);
    expect(channels.size).toBeGreaterThan(5);
    // :root 里的令牌定义本身就是字面量，扫描要按行跳过它们——把跳过关掉会当场报出
    // 29 条（每个十六进制令牌各一条），所以本用例全绿同时也证明了跳过逻辑还生效。
    expect(findStateLiterals([...hexes], new Set(channels.keys()))).toEqual([]);
  });

  it("keeps exactly one token name per state color value", () => {
    const { hexes } = stateTokens(readFileSync(STYLES_CSS, "utf8"));
    const seen = new Map();
    const dup = [];
    for (const [name, hex] of hexes) {
      if (seen.has(hex)) dup.push(`${seen.get(hex)} 与 ${name} 同为 ${hex}`);
      seen.set(hex, name);
    }
    // 同一个值两个名字，就等于把「改一处」又变回「改两处」，还多了一层找不齐的引用。
    expect(dup).toEqual([]);
  });

  it("keeps every channel token in sync with its hex twin", () => {
    const { hexes, channels } = stateTokens(readFileSync(STYLES_CSS, "utf8"));
    const drift = [];
    for (const [name, [r, g, b]] of channels) {
      const base = name.slice(0, -"-rgb".length);
      if (!hexes.has(base)) continue; // 没有同名 hex 版本，无从比对
      const hex = hexes.get(base);
      const same = parseInt(hex.slice(1, 3), 16) === r && parseInt(hex.slice(3, 5), 16) === g && parseInt(hex.slice(5, 7), 16) === b;
      if (!same) drift.push(`${base}: ${hex} 与 ${name}: ${r} ${g} ${b}`);
    }
    // 「换主题色时改一处 hex + 一处通道值」是注释里的约定，靠人记迟早会漏：
    // hex 改了、通道值没改，半透明的那批（聚焦环、底纹）就悄悄留在旧色上。
    expect(drift).toEqual([]);
    expect([...channels].length).toBeGreaterThan(0);
  });
});
