// The house feature map: one file says what each surface of an app does.
// Standard: standards/feature-map.md in github.com/michellzappa/factory.
// App repos vendor this file into vendor/factory/ with tools/sync.mjs. Never edit
// the vendored copy: change it in the factory repo and sync again.
//
// Usage (run from anywhere inside the app repo):
//   node vendor/factory/features.mjs --check   features.json follows the standard and FEATURES.md is current (exit 1 on a problem)
//   node vendor/factory/features.mjs --write   write FEATURES.md from features.json
//   node vendor/factory/features.mjs --gaps    list the partial and planned cells with their refs
//
// The repo may set its file names in features.config.json:
//   { "file": "features.json", "output": "FEATURES.md" }
// Node built-ins only.

import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const STATUSES = ['ships', 'partial', 'planned', 'no'];
export const MARKS = { ships: '✓', partial: '◐', planned: '○', no: '–' };
export const CONFIG = 'features.config.json';
const ID_RE = /^[a-z0-9][a-z0-9-]*$/;
const REF_RE = /^[a-z0-9-]+#\d+$/;
const NEEDS_REF = ['partial', 'planned'];
const TOP_FIELDS = ['surfaces', 'features'];
const SURFACE_FIELDS = ['id', 'name', 'job'];
const FEATURE_FIELDS = ['id', 'name', 'area', 'owner', 'surfaces', 'notes', 'refs'];

/** features.config.json. Every key is optional. */
export function readConfig(root) {
  const file = join(root, CONFIG);
  const config = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {};
  return { file: config.file ?? 'features.json', output: config.output ?? 'FEATURES.md' };
}

const isText = (v) => typeof v === 'string' && v.trim() !== '';

/** Why the map breaks the standard; empty when it does not. `map` is the parsed JSON. */
export function mapProblems(map) {
  const p = [];
  if (!map || typeof map !== 'object' || Array.isArray(map)) return ['the file is a JSON object with "surfaces" and "features"'];
  for (const key of Object.keys(map)) if (!TOP_FIELDS.includes(key)) p.push(`unknown top-level field "${key}"`);
  if (!Array.isArray(map.surfaces) || map.surfaces.length === 0) return [...p, '"surfaces" is a list with at least one surface'];
  if (!Array.isArray(map.features)) return [...p, '"features" is a list'];

  const surfaceIds = [];
  for (const [i, s] of map.surfaces.entries()) {
    const at = `surfaces[${i}]`;
    if (!s || typeof s !== 'object') {
      p.push(`${at}: must be an object`);
      continue;
    }
    if (!ID_RE.test(s.id ?? '')) p.push(`${at}: id is lower case kebab, like "mac"`);
    else if (surfaceIds.includes(s.id)) p.push(`${at}: surface id "${s.id}" appears twice`);
    else surfaceIds.push(s.id);
    if (!isText(s.name)) p.push(`${at}: name is required`);
    if (!isText(s.job)) p.push(`${at}: job is required`);
    for (const key of Object.keys(s)) if (!SURFACE_FIELDS.includes(key)) p.push(`${at}: unknown field "${key}"`);
  }

  const seen = new Set();
  for (const [i, f] of map.features.entries()) {
    const at = `features[${i}]${isText(f?.id) ? ` (${f.id})` : ''}`;
    if (!f || typeof f !== 'object') {
      p.push(`${at}: must be an object`);
      continue;
    }
    if (!ID_RE.test(f.id ?? '')) p.push(`${at}: id is lower case kebab`);
    else if (seen.has(f.id)) p.push(`${at}: id "${f.id}" appears twice`);
    else seen.add(f.id);
    if (!isText(f.name)) p.push(`${at}: name is required`);
    if (!isText(f.area)) p.push(`${at}: area is required`);
    if (f.owner !== undefined && !isText(f.owner)) p.push(`${at}: owner is a non-empty string`);
    if (f.notes !== undefined && !isText(f.notes)) p.push(`${at}: notes is a non-empty string`);
    for (const key of Object.keys(f)) if (!FEATURE_FIELDS.includes(key)) p.push(`${at}: unknown field "${key}"`);
    for (const key of ['name', 'area', 'owner', 'notes']) {
      if (typeof f[key] === 'string' && f[key].includes('—')) p.push(`${at}: no em dashes in ${key}`);
    }

    const refs = f.refs ?? [];
    if (!Array.isArray(refs) || refs.some((r) => !REF_RE.test(r))) p.push(`${at}: refs is a list of repo#12`);

    if (!f.surfaces || typeof f.surfaces !== 'object' || Array.isArray(f.surfaces)) {
      p.push(`${at}: surfaces is an object, one status per surface`);
      continue;
    }
    for (const id of surfaceIds) if (!(id in f.surfaces)) p.push(`${at}: lists no status for surface "${id}"`);
    for (const [id, status] of Object.entries(f.surfaces)) {
      if (!surfaceIds.includes(id)) p.push(`${at}: surface "${id}" is not in "surfaces"`);
      else if (!STATUSES.includes(status)) p.push(`${at}: ${id} is "${status}", use one of ${STATUSES.join(', ')}`);
    }
    const gap = Object.entries(f.surfaces).filter(([, s]) => NEEDS_REF.includes(s)).map(([id]) => id);
    if (gap.length && (!Array.isArray(refs) || refs.length === 0)) {
      p.push(`${at}: ${gap.join(', ')} is partial or planned and the feature has no ref (an open issue)`);
    }
  }
  return p;
}

const cell = (text) => String(text).replace(/\|/g, '\\|').replace(/\n/g, ' ');

/** FEATURES.md as text: the surface jobs, then one table per area, then the legend. */
export function render(map, { source = 'features.json' } = {}) {
  const out = [
    '# Features',
    '',
    `Generated from \`${source}\` by \`node vendor/factory/features.mjs --write\`. Do not edit this file by hand.`,
    '',
    '## Surfaces',
    '',
    '| Surface | Job |',
    '|---|---|',
    ...map.surfaces.map((s) => `| ${cell(s.name)} (\`${s.id}\`) | ${cell(s.job)} |`),
    '',
    `Legend: ${STATUSES.map((s) => `${MARKS[s]} ${s}`).join(', ')}. "no" means the surface job excludes the feature.`,
    '',
  ];
  const areas = [...new Set(map.features.map((f) => f.area))];
  for (const area of areas) {
    out.push(`## ${area}`, '', `| Feature | ${map.surfaces.map((s) => cell(s.name)).join(' | ')} | Notes |`, `|---|${map.surfaces.map(() => ':-:').join('|')}|---|`);
    for (const f of map.features.filter((x) => x.area === area)) {
      const notes = [f.notes, ...(f.refs ?? []).length ? [(f.refs ?? []).join(', ')] : []].filter(Boolean).join(' ');
      out.push(`| ${cell(f.name)} | ${map.surfaces.map((s) => MARKS[f.surfaces[s.id]] ?? '?').join(' | ')} | ${cell(notes)} |`);
    }
    out.push('');
  }
  return `${out.join('\n').trimEnd()}\n`;
}

/** The partial and planned cells: { feature, surface, status, refs }. */
export function gaps(map) {
  return map.features.flatMap((f) => Object.entries(f.surfaces)
    .filter(([, status]) => NEEDS_REF.includes(status))
    .map(([surface, status]) => ({ feature: f.id, surface, status, refs: f.refs ?? [] })));
}

/** Every problem in the repo's feature map. */
export function checkRepo(root, config = readConfig(root)) {
  const file = join(root, config.file);
  if (!existsSync(file)) return [`${config.file}: the file is missing`];
  let map;
  try {
    map = JSON.parse(readFileSync(file, 'utf8'));
  } catch (error) {
    return [`${config.file}: not valid JSON (${error.message})`];
  }
  const problems = mapProblems(map).map((m) => `${config.file}: ${m}`);
  if (problems.length) return problems;
  const out = join(root, config.output);
  if (!existsSync(out)) return [`${config.output}: missing. Run: node vendor/factory/features.mjs --write`];
  if (readFileSync(out, 'utf8') !== render(map, { source: config.file })) {
    return [`${config.output}: out of date. Run: node vendor/factory/features.mjs --write`];
  }
  return [];
}

/** Writes FEATURES.md. Throws when the map is invalid. */
export function writeRepo(root, config = readConfig(root)) {
  const map = JSON.parse(readFileSync(join(root, config.file), 'utf8'));
  const problems = mapProblems(map);
  if (problems.length) throw new Error(problems.map((m) => `${config.file}: ${m}`).join('\n'));
  writeFileSync(join(root, config.output), render(map, { source: config.file }));
  return map.features.length;
}

function repoRoot() {
  return execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
}

function main(argv) {
  const root = repoRoot();
  const config = readConfig(root);
  const [mode] = argv;
  if (mode === '--check') {
    const problems = checkRepo(root, config);
    if (problems.length) {
      for (const m of problems) console.error(m);
      console.error('\nSee standards/feature-map.md in github.com/michellzappa/factory.');
      process.exitCode = 1;
    } else {
      console.log(`features: ${JSON.parse(readFileSync(join(root, config.file), 'utf8')).features.length} feature(s) ok`);
    }
    return;
  }
  if (mode === '--write') {
    console.log(`features: wrote ${config.output} (${writeRepo(root, config)} feature(s))`);
    return;
  }
  if (mode === '--gaps') {
    const map = JSON.parse(readFileSync(join(root, config.file), 'utf8'));
    const list = gaps(map);
    for (const g of list) console.log(`${g.status.padEnd(7)} ${g.feature} on ${g.surface}: ${g.refs.join(', ')}`);
    console.log(`features: ${list.length} gap(s)`);
    return;
  }
  console.error('usage: features.mjs [--check | --write | --gaps]');
  process.exitCode = 2;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
