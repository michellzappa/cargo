#!/usr/bin/env node
// Docs freshness (factory standards/gates.md section 5).
// A doc under docs/ that describes code has front matter:
//   ---
//   verified: YYYY-MM-DD
//   owns:
//     - Sources/Cargo/Services/CargoSources.swift
//     - Sources/Cargo/Services/Other.swift#Symbol
//   ---
// A doc is stale when an owned path has a commit with an author date after
// `verified`, or an uncommitted change (counts as today). An owned path that
// does not exist is an error. A doc with no front matter is not checked.
//
//   docs-freshness.mjs            fail on a stale doc (full mode, CI)
//   docs-freshness.mjs --staged   fail when staged changes touch owned code and
//                                 the doc's `verified` is not moved in the same commit
// The fix: read the doc against the code, change the doc or move the date.
// Never move the date without the read.
import { execFileSync } from "node:child_process";
import { readFileSync, readdirSync, statSync, existsSync } from "node:fs";
import { join } from "node:path";

const staged = process.argv.includes("--staged");
const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
const git = (...a) => execFileSync("git", a, { cwd: root, encoding: "utf8" }).trim();
const today = new Date().toISOString().slice(0, 10);

function* markdown(dir) {
  for (const e of readdirSync(dir)) {
    const p = join(dir, e);
    if (statSync(p).isDirectory()) yield* markdown(p);
    else if (p.endsWith(".md")) yield p;
  }
}

function frontMatter(text) {
  const m = text.match(/^---\n([\s\S]*?)\n---\n/);
  if (!m) return null;
  const out = { verified: null, owns: [] };
  let inOwns = false;
  for (const line of m[1].split("\n")) {
    const v = line.match(/^verified:\s*(\S+)\s*$/);
    if (v) { out.verified = v[1]; inOwns = false; continue; }
    const inline = line.match(/^owns:\s*\[(.*)\]\s*$/);
    if (inline) { out.owns = inline[1].split(",").map((s) => s.trim()).filter(Boolean); inOwns = false; continue; }
    if (/^owns:\s*$/.test(line)) { inOwns = true; continue; }
    const item = line.match(/^\s+-\s+(\S.*?)\s*$/);
    if (inOwns && item) { out.owns.push(item[1]); continue; }
    if (/^\S/.test(line)) inOwns = false;
  }
  return out;
}

const problems = [];
const docsDir = join(root, "docs");
const dirty = new Set(execFileSync("git", ["status", "--porcelain", "-uall"], { cwd: root, encoding: "utf8" }).trimEnd().split("\n").filter(Boolean).map((l) => l.slice(3).replace(/^.* -> /, "")));
const stagedFiles = new Set(git("diff", "--cached", "--name-only").split("\n").filter(Boolean));
let checked = 0;

for (const file of existsSync(docsDir) ? markdown(docsDir) : []) {
  const rel = file.slice(root.length + 1);
  const fm = frontMatter(readFileSync(file, "utf8"));
  if (!fm) continue;
  checked++;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(fm.verified ?? "")) { problems.push(`${rel}: front matter needs verified: YYYY-MM-DD`); continue; }
  if (!fm.owns.length) { problems.push(`${rel}: front matter needs a non-empty owns list`); continue; }
  for (const entry of fm.owns) {
    const path = entry.split("#")[0];
    if (!existsSync(join(root, path))) { problems.push(`${rel}: owns path does not exist: ${path}`); continue; }
    if (staged) {
      const touched = [...stagedFiles].some((f) => f === path || (path.endsWith("/") && f.startsWith(path)));
      if (!touched) continue;
      let moved = false;
      if (stagedFiles.has(rel)) {
        const diff = git("diff", "--cached", "-U0", "--", rel);
        moved = /^\+verified:/m.test(diff) || fm.verified >= today;
      }
      if (!moved) problems.push(`${rel}: staged change to ${path}, but verified did not move. Read the doc against the code, then set verified: ${today}`);
      continue;
    }
    const last = git("log", "-1", "--format=%as", "--", path);
    const isDirty = [...dirty].some((f) => f === path || (path.endsWith("/") && f.startsWith(path)));
    const when = isDirty ? today : last;
    if (when > fm.verified) problems.push(`${rel}: stale. ${path} changed ${when}${isDirty ? " (uncommitted)" : ""}, verified ${fm.verified}. Read the doc against the code, then set verified: ${today}`);
  }
}

if (problems.length) {
  console.error([...new Set(problems)].join("\n"));
  console.error(`docs-freshness: ${new Set(problems).size} problem(s).`);
  process.exit(1);
}
console.log(`docs-freshness: ok (${checked} docs)`);
