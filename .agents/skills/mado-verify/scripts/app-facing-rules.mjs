import { spawnSync } from 'node:child_process';
import { gitEnv } from './gate-policy.mjs';

// D06: The local gate, Hosted preaudit and evidence review call this same interface with
// their D05-pinned commits and complete Git path list. It never reads live policy files.
export const RULES_PATH = '.agents/skills/mado-verify/scripts/app-facing-rules.json';
const LEGACY_SCRIPTS = Object.freeze([
  '.agents/skills/mado-delegator/scripts/owner-gates.sh',
  `.agents/skills/${'pic' + 'see'}-delegator/scripts/owner-gates.sh`
]);
const LEGACY_DECLARATION = "app_facing='^(App/|AppTests/|project\\.yml$|Packages/MadoKit/Sources/MadoMacUI/)'";
const LEGACY_RULES = Object.freeze([
  { type: 'prefix', path: 'App/' },
  { type: 'prefix', path: 'AppTests/' },
  { type: 'exact', path: 'project.yml' },
  { type: 'prefix', path: 'Packages/MadoKit/Sources/MadoMacUI/' }
]);

function git(worktree, args) {
  // #1206 fix1: no inherited GIT_* variables and no replace refs decide which commits and rules are read.
  const result = spawnSync('git', ['--no-replace-objects', ...args], { cwd: worktree, env: gitEnv(), encoding: 'utf8', maxBuffer: 1024 * 1024 });
  if (result.error || result.status !== 0) throw new Error(`Git could not read ${args[0]}`);
  return result.stdout;
}

function blobOrNull(worktree, commit, file, allowedModes = ['100644']) {
  // ls-tree distinguishes a missing path from a failed blob read. Never execute
  // historical JavaScript or shell; show only returns committed bytes.
  const tree = git(worktree, ['ls-tree', '-z', commit, '--', file]);
  if (tree === '') return null;
  const record = tree.split('\0')[0];
  if (!record.endsWith(`\t${file}`) || !allowedModes.some(mode => record.startsWith(`${mode} blob `)))
    throw new Error(`Unsupported policy blob: ${file}`);
  return git(worktree, ['show', `${commit}:${file}`]);
}

function validateRules(data) {
  if (!data || Array.isArray(data) || Object.keys(data).sort().join(',') !== 'rules,version' || data.version !== 1 || !Array.isArray(data.rules))
    throw new Error('Unsupported or damaged App-facing rules');
  return data.rules.map(rule => {
    if (!rule || Array.isArray(rule) || Object.keys(rule).sort().join(',') !== 'path,type' ||
      !['exact', 'prefix'].includes(rule.type) || typeof rule.path !== 'string' || !rule.path ||
      rule.path.startsWith('/') || rule.path.includes('\\') || rule.path.includes('\0') ||
      rule.path.split('/').some(segment => segment === '.' || segment === '..') ||
      (rule.type === 'prefix') !== rule.path.endsWith('/'))
      throw new Error('Invalid App-facing match rule');
    return rule;
  });
}

function rulesAt(worktree, commit) {
  const blob = blobOrNull(worktree, commit, RULES_PATH);
  if (blob !== null) return validateRules(JSON.parse(blob));
  // A shallow boundary hides earlier introduction and deletion of this file.
  // A missing blob therefore cannot prove that the legacy declaration applies.
  if (git(worktree, ['rev-parse', '--is-shallow-repository']).trim() === 'true')
    throw new Error('shallow history cannot prove legacy App-facing policy');
  // A deleted declarative file is never a valid legacy policy, even if a script
  // still contains the old line. This also covers add-then-delete in one range.
  if (git(worktree, ['log', '--full-history', '-1', '--format=%H', commit, '--', RULES_PATH]).trim())
    throw new Error('App-facing rules were deleted');
  const found = LEGACY_SCRIPTS.map(file => blobOrNull(worktree, commit, file, ['100644', '100755'])).filter(x => x !== null);
  if (found.length !== 1) throw new Error('Historical App-facing declaration not found uniquely');
  const declarations = found[0].split(/\r?\n/).filter(line => line.includes('app_facing='));
  if (declarations.length !== 1 || declarations[0] !== LEGACY_DECLARATION)
    throw new Error('Unknown historical App-facing declaration');
  return LEGACY_RULES;
}

export function appFacingAtCommits({ worktree, mergeBase, head, paths }) {
  try {
    if (typeof worktree !== 'string' || !/^[0-9a-f]{40}$|^[0-9a-f]{64}$/.test(mergeBase) ||
      !/^[0-9a-f]{40}$|^[0-9a-f]{64}$/.test(head) ||
      !Array.isArray(paths) || paths.length === 0 || paths.some(p => typeof p !== 'string' || p.length === 0))
      throw new Error('Invalid pinned range or path list');
    if (git(worktree, ['cat-file', '-t', mergeBase]).trim() !== 'commit' ||
      git(worktree, ['cat-file', '-t', head]).trim() !== 'commit')
      throw new Error('Pinned object is not a commit');
    git(worktree, ['merge-base', '--is-ancestor', mergeBase, head]);
    // D07 is a path trigger outside the declarative policy. Read no policy
    // content here: even an empty, damaged or deleted rules blob cannot cancel it.
    if (paths.includes(RULES_PATH))
      return { mustRun: true, cannotSkip: true, oldMatched: false, newMatched: false, reason: 'App-facing rules file changed' };
    const oldRules = rulesAt(worktree, mergeBase);
    const newRules = rulesAt(worktree, head);
    const matches = set => paths.some(file => set.some(rule => rule.type === 'exact' ? file === rule.path : file.startsWith(rule.path)));
    const oldMatched = matches(oldRules);
    const newMatched = matches(newRules);
    const mustRun = oldMatched || newMatched;
    return { mustRun, cannotSkip: mustRun, oldMatched, newMatched, reason: mustRun ? 'App-facing path matched' : 'No App-facing path matched' };
  } catch (error) {
    return { mustRun: true, cannotSkip: true, oldMatched: null, newMatched: null, reason: `Uncertain App-facing policy: ${error.message}` };
  }
}
