import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, relative, resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const etsRoot = join(root, 'entry', 'src', 'main', 'ets');
const errors = [];

function walk(dir, suffix, out = []) {
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    const stat = statSync(full);
    if (stat.isDirectory()) {
      walk(full, suffix, out);
    } else if (full.endsWith(suffix)) {
      out.push(full);
    }
  }
  return out;
}

function fail(message) {
  errors.push(message);
}

function parseJson5(text) {
  let index = 0;

  function skipSpaceAndComments() {
    while (index < text.length) {
      const ch = text[index];
      if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\f' || ch === '\v' || ch === '\ufeff' || ch === '\u00a0') {
        index += 1;
        continue;
      }
      if (ch === '/' && text[index + 1] === '/') {
        index += 2;
        while (index < text.length && text[index] !== '\n' && text[index] !== '\r') index += 1;
        continue;
      }
      if (ch === '/' && text[index + 1] === '*') {
        const end = text.indexOf('*/', index + 2);
        if (end < 0) throw new Error('unterminated block comment');
        index = end + 2;
        continue;
      }
      break;
    }
  }

  function parseString() {
    const quote = text[index];
    index += 1;
    let value = '';
    while (index < text.length) {
      const ch = text[index];
      index += 1;
      if (ch === quote) return value;
      if (ch === '\n' || ch === '\r') throw new Error('unescaped newline in string');
      if (ch !== '\\') {
        value += ch;
        continue;
      }
      if (index >= text.length) throw new Error('unterminated escape');
      const escape = text[index];
      index += 1;
      if (escape === '\n' || escape === '\r') {
        if (escape === '\r' && text[index] === '\n') index += 1;
        continue;
      }
      if (escape === '0') {
        const next = text[index];
        if (next !== undefined && next >= '0' && next <= '9') {
          throw new Error('invalid zero escape');
        }
        value += '\0';
        continue;
      }
      if (escape >= '1' && escape <= '9') {
        throw new Error('invalid numeric escape');
      }
      const simple = { b: '\b', f: '\f', n: '\n', r: '\r', t: '\t', v: '\v' };
      if (Object.prototype.hasOwnProperty.call(simple, escape)) {
        value += simple[escape];
        continue;
      }
      if (escape === 'x') {
        const hex = text.slice(index, index + 2);
        if (!/^[0-9a-fA-F]{2}$/.test(hex)) throw new Error('invalid hex escape');
        value += String.fromCharCode(parseInt(hex, 16));
        index += 2;
        continue;
      }
      if (escape === 'u') {
        const hex = text.slice(index, index + 4);
        if (!/^[0-9a-fA-F]{4}$/.test(hex)) throw new Error('invalid unicode escape');
        value += String.fromCharCode(parseInt(hex, 16));
        index += 4;
        continue;
      }
      value += escape;
    }
    throw new Error('unterminated string');
  }

  function parseIdentifier() {
    const match = /^[A-Za-z_$][A-Za-z0-9_$]*/.exec(text.slice(index));
    if (match === null) throw new Error('invalid identifier');
    index += match[0].length;
    return match[0];
  }

  function parseNumber() {
    const match = /^[+-]?(?:0[xX][0-9a-fA-F]+|Infinity|NaN|(?:(?:0|[1-9]\d*)(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)/.exec(text.slice(index));
    if (match === null) throw new Error('invalid number');
    index += match[0].length;
    const token = match[0];
    const unsigned = token.startsWith('+') || token.startsWith('-') ? token.slice(1) : token;
    if (unsigned.startsWith('0x') || unsigned.startsWith('0X')) {
      const sign = token.startsWith('-') ? -1 : 1;
      return sign * parseInt(unsigned.slice(2), 16);
    }
    return Number(token);
  }

  function parseObject() {
    index += 1;
    const result = {};
    skipSpaceAndComments();
    if (text[index] === '}') {
      index += 1;
      return result;
    }
    while (index < text.length) {
      skipSpaceAndComments();
      let key;
      if (text[index] === '"' || text[index] === "'") {
        key = parseString();
      } else {
        key = parseIdentifier();
      }
      skipSpaceAndComments();
      if (text[index] !== ':') throw new Error('expected colon');
      index += 1;
      const value = parseValue();
      result[key] = value;
      skipSpaceAndComments();
      if (text[index] === '}') {
        index += 1;
        return result;
      }
      if (text[index] !== ',') throw new Error('expected comma or closing brace');
      index += 1;
      skipSpaceAndComments();
      if (text[index] === '}') {
        index += 1;
        return result;
      }
    }
    throw new Error('unterminated object');
  }

  function parseArray() {
    index += 1;
    const result = [];
    skipSpaceAndComments();
    if (text[index] === ']') {
      index += 1;
      return result;
    }
    while (index < text.length) {
      const value = parseValue();
      result.push(value);
      skipSpaceAndComments();
      if (text[index] === ']') {
        index += 1;
        return result;
      }
      if (text[index] !== ',') throw new Error('expected comma or closing bracket');
      index += 1;
      skipSpaceAndComments();
      if (text[index] === ']') {
        index += 1;
        return result;
      }
    }
    throw new Error('unterminated array');
  }

  function parseValue() {
    skipSpaceAndComments();
    const ch = text[index];
    if (ch === '{') return parseObject();
    if (ch === '[') return parseArray();
    if (ch === '"' || ch === "'") return parseString();
    if (ch === undefined) throw new Error('unexpected end of input');
    const wordMatch = /^(?:true|false|null)\b/.exec(text.slice(index));
    if (wordMatch !== null) {
      index += wordMatch[0].length;
      if (wordMatch[0] === 'true') return true;
      if (wordMatch[0] === 'false') return false;
      return null;
    }
    if (/^[+-.0-9]/.test(ch) || text.startsWith('Infinity', index) || text.startsWith('NaN', index)) {
      return parseNumber();
    }
    throw new Error(`unexpected token at ${index}`);
  }

  const value = parseValue();
  skipSpaceAndComments();
  if (index !== text.length) throw new Error(`trailing data at ${index}`);
  return value;
}

function validateJson(file) {
  try {
    JSON.parse(readFileSync(file, 'utf8'));
  } catch (error) {
    fail(`${relative(root, file)}: invalid JSON (${error.message})`);
  }
}

function validateJson5(file) {
  try {
    parseJson5(readFileSync(file, 'utf8'));
  } catch (error) {
    fail(`${relative(root, file)}: invalid JSON5 (${error.message})`);
  }
}

for (const dir of ['.', 'AppScope', 'entry', 'hvigor']) {
  const scan = (folder) => {
    if (!existsSync(folder)) return;
    for (const name of readdirSync(folder)) {
      if (name === 'node_modules' || name === 'oh_modules' || name === 'build' || name === '.hvigor') continue;
      const full = join(folder, name);
      const stat = statSync(full);
      if (stat.isDirectory()) {
        if (folder === root && ['tests', 'scripts', 'ios', 'server', 'web', 'Android'].includes(name)) continue;
        scan(full);
      } else if (name.endsWith('.json')) {
        validateJson(full);
      } else if (name.endsWith('.json5')) {
        validateJson5(full);
      }
    }
  };
  scan(join(root, dir));
}

const pagesProfile = JSON.parse(readFileSync(join(root, 'entry', 'src', 'main', 'resources', 'base', 'profile', 'main_pages.json'), 'utf8'));
const listedPages = new Set(pagesProfile.src || []);
const pageFiles = readdirSync(join(etsRoot, 'pages')).filter((name) => name.endsWith('.ets'));
for (const page of listedPages) {
  const file = join(etsRoot, `${page}.ets`);
  if (!existsSync(file)) {
    fail(`main_pages.json lists missing page: ${page}`);
  }
}
for (const file of pageFiles) {
  const rel = `pages/${file.replace(/\.ets$/, '')}`;
  if (!listedPages.has(rel)) {
    fail(`page file is not listed in main_pages.json: ${rel}`);
  }
  const source = readFileSync(join(etsRoot, 'pages', file), 'utf8');
  if (!source.includes('@Entry')) {
    fail(`${rel}: missing @Entry decorator`);
  }
  if (!source.includes('export struct') && !source.includes('struct')) {
    fail(`${rel}: missing struct component`);
  }
}

const colorBase = JSON.parse(readFileSync(join(root, 'entry', 'src', 'main', 'resources', 'base', 'element', 'color.json'), 'utf8'));
const colorDark = JSON.parse(readFileSync(join(root, 'entry', 'src', 'main', 'resources', 'dark', 'element', 'color.json'), 'utf8'));
const colorNames = new Set((colorBase.color || []).map((item) => item.name));
for (const item of colorDark.color || []) {
  if (!colorNames.has(item.name)) {
    fail(`dark color "${item.name}" is missing from base colors`);
  }
}
const stringBase = JSON.parse(readFileSync(join(root, 'entry', 'src', 'main', 'resources', 'base', 'element', 'string.json'), 'utf8'));
const stringNames = new Set((stringBase.string || []).map((item) => item.name));
const appStrings = JSON.parse(readFileSync(join(root, 'AppScope', 'resources', 'base', 'element', 'string.json'), 'utf8'));
for (const item of appStrings.string || []) stringNames.add(item.name);

const mediaNames = new Set();
for (const folder of [join(root, 'AppScope', 'resources', 'base', 'media'), join(root, 'entry', 'src', 'main', 'resources', 'base', 'media')]) {
  for (const name of readdirSync(folder)) {
    mediaNames.add(name.replace(/\.[^.]+$/, ''));
  }
}

const sourceFiles = walk(etsRoot, '.ets').concat(walk(etsRoot, '.ts'));
const allSources = [];
for (const file of sourceFiles) {
  const rel = relative(root, file).replaceAll('\\', '/');
  const source = readFileSync(file, 'utf8');
  allSources.push({ rel, source });
  if (!source.includes('GNU Affero General Public License')) {
    fail(`${rel}: missing AGPL license header`);
  }
  if (/:\s*any\b|\bas\s+any\b|<any>/.test(source)) {
    fail(`${rel}: uses forbidden any type`);
  }
  const imports = [...source.matchAll(/from\s+['"]([^'"]+)['"]/g)].map((match) => match[1]);
  for (const spec of imports) {
    if (!spec.startsWith('.')) continue;
    const base = resolve(dirname(file), spec);
    const candidates = [base, `${base}.ets`, `${base}.ts`, join(base, 'index.ets'), join(base, 'index.ts')];
    if (!candidates.some((candidate) => existsSync(candidate) && statSync(candidate).isFile())) {
      fail(`${rel}: unresolved import "${spec}"`);
    }
  }
  for (const match of source.matchAll(/\$r\(['"]app\.(color|string|media)\.([A-Za-z0-9_]+)['"]\)/g)) {
    const kind = match[1];
    const name = match[2];
    if (kind === 'color' && !colorNames.has(name)) fail(`${rel}: unknown color resource "${name}"`);
    if (kind === 'string' && !stringNames.has(name)) fail(`${rel}: unknown string resource "${name}"`);
    if (kind === 'media' && !mediaNames.has(name)) fail(`${rel}: unknown media resource "${name}"`);
  }
  if (/@Entry[\s\S]{0,120}struct/.test(source) && !rel.includes('/pages/')) {
    fail(`${rel}: @Entry page component outside pages/`);
  }
}

const requiredFiles = [
  'AppScope/app.json5',
  'build-profile.json5',
  'hvigorfile.ts',
  'oh-package.json5',
  'entry/src/main/module.json5',
  'entry/src/main/ets/entryability/EntryAbility.ets',
  'entry/src/main/ets/pages/Index.ets'
];
for (const rel of requiredFiles) {
  if (!existsSync(join(root, rel))) fail(`missing required file: ${rel}`);
}

if (errors.length > 0) {
  console.error(`HarmonyOS static check failed (${errors.length}):`);
  for (const error of errors) console.error(`  - ${error}`);
  process.exit(1);
}
console.log(`HarmonyOS static check passed: ${allSources.length} ArkTS/TS sources, ${listedPages.size} pages, ${colorNames.size} colors.`);
