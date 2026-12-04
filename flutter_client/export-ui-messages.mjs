import { readFile, writeFile } from 'node:fs/promises';
import ts from 'typescript';

async function messages(name) {
  const source = await readFile(new URL(`../src/i18n/messages/${name}.ts`, import.meta.url), 'utf8');
  const code = ts.transpileModule(source, { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText;
  const exports = {};
  new Function('exports', code)(exports);
  return exports.default;
}
const [zh, en] = await Promise.all([messages('zh-CN'), messages('en')]);
const pairs = new Map();
function visit(chinese, english) {
  for (const [key, value] of Object.entries(chinese)) {
    if (typeof value === 'string' && typeof english?.[key] === 'string') pairs.set(value, english[key]);
    else if (typeof value === 'object') visit(value, english?.[key]);
  }
}
visit(zh, en);
const literal = value => JSON.stringify(value).replaceAll('$', '\\$');
await writeFile(new URL('./lib/original_messages.dart', import.meta.url),
  `const originalEnglish = <String, String>{\n${[...pairs].map(([zh, en]) => `  ${literal(zh)}: ${literal(en)},`).join('\n')}\n};\n`);
