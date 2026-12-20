// #1159: one fixture root for the skill-script tests. The scripts refuse /tmp on purpose (#941), so a test fixture must
// live in a writable directory whose real path is outside /tmp, /private/tmp and the checkout. Candidates, in order:
//   1. MADO_TEST_FIXTURE_ROOT, if set: fails fast when invalid, with no fallback;
//   2. os.tmpdir();
//   3. RUNNER_TEMP;
//   4. a private folder under the user's cache dir, created 0700 if missing.
// When none qualifies, the error names every path checked and why it was refused. Call it once per test file, in
// before(), and allocate each fixture under the returned root with mkdtemp, registering cleanup right after.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export const FIXTURE_ROOT_ENV = 'MADO_TEST_FIXTURE_ROOT';
export const TMP_ROOTS = ['/tmp', '/private/tmp'];
const here = path.dirname(fileURLToPath(import.meta.url));

// By path component: /tmp-x is not under /tmp.
export function isUnder(child, parent) {
  const rel = path.relative(parent, child);
  return rel === '' || (rel !== '..' && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel));
}

export function cacheFixtureDir(home, platform) {
  return platform === 'darwin'
    ? path.join(home, 'Library', 'Caches', 'mado-test-fixtures')
    : path.join(home, '.cache', 'mado-test-fixtures');
}

function checkoutOf(dir) {
  const r = spawnSync('git', ['rev-parse', '--show-toplevel'], { cwd: dir, encoding: 'utf8' });
  if (r.status !== 0 || !r.stdout.trim()) return null;
  try { return fs.realpathSync(r.stdout.trim()); } catch { return null; }
}

// The real path p would have: the real path of its nearest existing ancestor plus the rest. Lets the cache candidate be
// refused before anything is created under /tmp or the checkout.
function wouldBeReal(p) {
  let base = p;
  const rest = [];
  while (!fs.existsSync(base)) {
    const up = path.dirname(base);
    if (up === base) break;
    rest.unshift(path.basename(base));
    base = up;
  }
  try { return path.join(fs.realpathSync(base), ...rest); } catch { return p; }
}

function placement(p, real, { tmpRoots, checkout }) {
  const roots = [...new Set(tmpRoots.flatMap(t => { try { return [t, fs.realpathSync(t)]; } catch { return [t]; } }))];
  const tmp = roots.find(t => isUnder(p, t) || isUnder(real, t));
  if (tmp) return `real path ${real} is under ${tmp}`;
  if (checkout && (isUnder(real, checkout) || isUnder(p, checkout))) return `real path ${real} is inside the checkout ${checkout}`;
  return null;
}

// Returns { real } or { reason }.
function qualify(p, ctx) {
  if (!path.isAbsolute(p)) return { reason: 'not an absolute path' };
  // The literal path first: a missing /tmp path is refused as under /tmp (Linux has no /private/tmp at all).
  const literal = placement(p, p, ctx);
  if (literal) return { reason: literal.replace(/^real path/, 'path') };
  let st;
  try { st = fs.statSync(p); } catch { return { reason: 'does not exist' }; }
  if (!st.isDirectory()) return { reason: 'not a directory' };
  const real = fs.realpathSync(p);
  const misplaced = placement(p, real, ctx);
  if (misplaced) return { reason: misplaced };
  try {
    fs.rmdirSync(fs.mkdtempSync(path.join(real, '.mado-fixture-probe-')));
  } catch (e) {
    return { reason: `not writable (${e.code || e.message})` };
  }
  return { real };
}

export function resolveFixtureRoot({
  env = process.env,
  tmpdir = os.tmpdir(),
  home = os.homedir(),
  platform = process.platform,
  checkout = checkoutOf(here),
  tmpRoots = TMP_ROOTS,
} = {}) {
  const ctx = { tmpRoots, checkout };
  const checked = [];
  const found = (source, root) => ({ root, source, checked });

  const override = env[FIXTURE_ROOT_ENV];
  if (override) {
    const q = qualify(override, ctx);
    if (!q.real) throw new Error(`fixture root: ${FIXTURE_ROOT_ENV}=${override} is refused: ${q.reason}`);
    checked.push({ source: FIXTURE_ROOT_ENV, path: override });
    return found(FIXTURE_ROOT_ENV, q.real);
  }
  checked.push({ source: FIXTURE_ROOT_ENV, path: null, reason: 'unset' });

  for (const [source, p] of [['os.tmpdir()', tmpdir], ['RUNNER_TEMP', env.RUNNER_TEMP]]) {
    if (!p) { checked.push({ source, path: null, reason: 'unset' }); continue; }
    const q = qualify(p, ctx);
    checked.push({ source, path: p, reason: q.reason });
    if (q.real) return found(source, q.real);
  }

  if (!home || !path.isAbsolute(home)) {
    checked.push({ source: 'cache', path: null, reason: `no home directory (${home ? `${home} is not absolute` : 'empty'})` });
  } else {
    const cache = cacheFixtureDir(home, platform);
    const early = placement(cache, wouldBeReal(cache), ctx);
    let q = { reason: early };
    if (!early) {
      try {
        fs.mkdirSync(cache, { recursive: true, mode: 0o700 });
        q = qualify(cache, ctx);
      } catch (e) {
        q = { reason: `cannot be created (${e.code || e.message})` };
      }
    }
    checked.push({ source: 'cache', path: cache, reason: q.reason });
    if (q.real) return found('cache', q.real);
  }

  const lines = checked.map(c => `  - ${c.source}${c.path ? ` ${c.path}` : ''}: ${c.reason}`);
  throw new Error([
    `fixture root: no writable directory outside ${tmpRoots.join(', ')} and the checkout${checkout ? ` (${checkout})` : ''}; checked:`,
    ...lines,
    `set ${FIXTURE_ROOT_ENV} to a writable directory outside them (the skill scripts refuse /tmp on purpose, #941).`,
  ].join('\n'));
}
