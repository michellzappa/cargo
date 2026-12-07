#!/usr/bin/env node
// Copy lint (factory standards/gates.md section 3). Scans the text of Swift
// string literals under the roots in scripts/copy-lint.json. Comments are not
// scanned: they are not rendered. An exception is a comment on the same line:
//   // cargo-lint:allow <rule>   (put the reason on the line above)
// An allow that matches nothing fails, so exceptions only shrink.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "..");
const config = JSON.parse(readFileSync(join(here, "copy-lint.json"), "utf8"));
const rules = Object.entries(config.rules).map(([name, r]) => ({
  name, message: r.message, re: new RegExp(r.pattern, r.flags ?? ""),
}));

function* swiftFiles(dir) {
  for (const e of readdirSync(dir)) {
    if (e === ".build") continue;
    const p = join(dir, e);
    if (statSync(p).isDirectory()) yield* swiftFiles(p);
    else if (p.endsWith(".swift")) yield p;
  }
}

// Returns literal segments { text, offset }. Interpolated code is skipped;
// string literals inside it are scanned on their own.
function literals(src) {
  const out = [];
  let i = 0;
  const len = src.length;
  function code(stopAtParen) {
    let depth = 0;
    while (i < len) {
      const c = src[i], n = src[i + 1];
      if (c === "/" && n === "/") { while (i < len && src[i] !== "\n") i++; continue; }
      if (c === "/" && n === "*") {
        let d = 1; i += 2;
        while (i < len && d) {
          if (src[i] === "/" && src[i + 1] === "*") { d++; i += 2; }
          else if (src[i] === "*" && src[i + 1] === "/") { d--; i += 2; }
          else i++;
        }
        continue;
      }
      if (c === "#" ) { // raw string: #"..."# (no interpolation scan)
        let h = 0; while (src[i + h] === "#") h++;
        if (src[i + h] === '"') {
          const close = '"' + "#".repeat(h);
          const start = i + h + 1;
          const end = src.indexOf(close, start);
          const stop = end < 0 ? len : end;
          out.push({ text: src.slice(start, stop), offset: start });
          i = stop + close.length; continue;
        }
      }
      if (c === '"') { str(); continue; }
      if (c === "(") depth++;
      if (c === ")") { if (stopAtParen && depth === 0) { i++; return; } depth--; }
      i++;
    }
  }
  function str() {
    const multi = src.startsWith('"""', i);
    i += multi ? 3 : 1;
    let start = i;
    while (i < len) {
      const c = src[i];
      if (c === "\\") {
        if (src[i + 1] === "(") {
          out.push({ text: src.slice(start, i), offset: start });
          i += 2; code(true); start = i; continue;
        }
        i += 2; continue;
      }
      if (multi ? src.startsWith('"""', i) : c === '"') {
        out.push({ text: src.slice(start, i), offset: start });
        i += multi ? 3 : 1; return;
      }
      if (!multi && c === "\n") { i++; return; }
      i++;
    }
  }
  code(false);
  return out;
}

const problems = [];
let scanned = 0;
const skipped = new Set(Object.keys(config.skipFiles));
const usedSkips = new Set();
for (const r of config.roots) {
  for (const file of swiftFiles(join(root, r))) {
    const rel = file.slice(root.length + 1);
    if (skipped.has(rel)) { usedSkips.add(rel); continue; }
    scanned++;
    const src = readFileSync(file, "utf8");
    const lines = src.split("\n");
    const allows = new Map(); // line index -> {rule: used}
    lines.forEach((l, idx) => {
      for (const m of l.matchAll(/cargo-lint:allow\s+([a-z-]+)/g)) {
        if (!allows.has(idx)) allows.set(idx, new Map());
        allows.get(idx).set(m[1], false);
      }
    });
    const lineStarts = [0];
    for (let k = 0; k < src.length; k++) if (src[k] === "\n") lineStarts.push(k + 1);
    const lineOf = (off) => {
      let lo = 0, hi = lineStarts.length - 1;
      while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (lineStarts[mid] <= off) lo = mid; else hi = mid - 1; }
      return lo;
    };
    for (const lit of literals(src)) {
      for (const rule of rules) {
        const re = new RegExp(rule.re.source, rule.re.flags.replace("g", "") + "g");
        for (const m of lit.text.matchAll(re)) {
          const ln = lineOf(lit.offset + m.index);
          const a = allows.get(ln);
          if (a?.has(rule.name)) { a.set(rule.name, true); continue; }
          problems.push(`${rel}:${ln + 1}: ${rule.name}: ${rule.message}: "${m[0]}"`);
        }
      }
    }
    for (const [ln, a] of allows) for (const [rule, used] of a) {
      if (!used) problems.push(`${rel}:${ln + 1}: unused cargo-lint:allow ${rule}. Remove it`);
    }
  }
}
for (const f of skipped) if (!usedSkips.has(f)) problems.push(`scripts/copy-lint.json: skipFiles entry ${f} does not exist. Remove it`);

if (problems.length) {
  console.error(problems.join("\n"));
  console.error(`copy-lint: ${problems.length} problem(s). Fix the copy, or add "// cargo-lint:allow <rule>" with the reason on the line above.`);
  process.exit(1);
}
console.log(`copy-lint: ok (${scanned} files)`);
