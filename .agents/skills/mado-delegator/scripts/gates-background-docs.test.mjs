import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// #930: gates started with a trailing '&' died when the calling shell ended. The one supported way to run owner-gates
// unattended is the harness running the bare command as the background job itself (Bash run_in_background; no '&',
// nohup or setsid); inside it each heavy lane still takes scripts/heavy-lock.sh in the foreground, one at a time. The
// guide, the delegator SKILL and AGENTS.md's heavy-lane rule must all say the same.
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../../..');
const read = rel => fs.readFileSync(path.join(repo, rel), 'utf8');
const docs = ['.agents/skills/mado-delegator/references/guide.md', '.agents/skills/mado-delegator/SKILL.md'];

test('#930 every line that runs owner-gates in the background names the supported run_in_background job', () => {
  for (const rel of docs) {
    const lines = read(rel).split('\n');
    const loose = lines.map((line, i) => [i + 1, line])
      .filter(([, line]) => /owner-gates/.test(line) && /background/i.test(line) && !/run_in_background/.test(line));
    assert.deepEqual(loose, [], `${rel}: owner-gates "in the background" without the supported invocation`);
    assert.ok(lines.some(line => /owner-gates\.sh/.test(line) && /run_in_background/.test(line)), `${rel} names the supported invocation`);
  }
});

test('#930 no doc starts owner-gates with a trailing &, nohup or setsid', () => {
  for (const rel of [...docs, 'AGENTS.md', 'docs/agents/heavy-lock.md']) {
    for (const [i, line] of read(rel).split('\n').entries()) {
      if (!/owner-gates/.test(line)) continue;
      assert.doesNotMatch(line, /owner-gates\.sh[^`|]*\s&(\s|`|$)/, `${rel}:${i + 1}`);
      assert.doesNotMatch(line, /(nohup|setsid)\s[^`]*owner-gates/, `${rel}:${i + 1}`);
    }
  }
});

test('#930 the guide and SKILL say the job is the harness background job, lanes still serial under the lock, wait for DONE', () => {
  for (const rel of docs) {
    const text = read(rel).replace(/\s+/g, ' ');
    assert.match(text, /run_in_background: true` and the bare command/, rel);
    assert.match(text, /no `&`, `nohup` or `setsid`/, rel);
    assert.match(text, /each heavy lane still takes `scripts\/heavy-lock\.sh` in the foreground, one at a time/, rel);
    assert.match(text, /start no other heavy job until the harness reports it finished/, rel);
  }
});

test("#930 AGENTS.md's foreground heavy-lane rule names owner-gates as its one background exception", () => {
  const rule = read('AGENTS.md').split('\n').find(line => line.includes('前台，一次一个'));
  assert.ok(rule, 'AGENTS.md keeps the foreground rule');
  assert.match(rule, /owner-gates\.sh/);
  assert.match(rule, /run_in_background/);
  assert.match(rule, /不加 `&`/);
  assert.match(rule, /DONE/);
});

// #930 fix1 (gpt H1, opus L1): this repository is public, so no file #930 adds or changes may name a user's home
// directory. A placeholder such as /Users/<name>/ is allowed; a real user name after /Users/ or /home/ is not.
const changed930 = [
  'AGENTS.md', '.claude/tdd-guardian/config.json', 'scripts/tdd/swift-lane.test.mjs',
  '.agents/skills/mado-delegator/SKILL.md', '.agents/skills/mado-delegator/references/guide.md',
  '.agents/skills/mado-delegator/references/templates/audit-brief.md',
  ...['dispatch-audit.sh', 'dispatch-audit.test.mjs', 'dispatch-claim.test.mjs', 'fixtures/dispatch-audit/fake-herdr.cjs',
    'fixtures/new-task/provision-fakes.mjs', 'gates-background-docs.test.mjs', 'hotspots.txt', 'new-task-provision.test.mjs',
    'new-task-worktree.sh', 'new-task-worktree.test.mjs', 'overlap-check.py', 'owner-gates.sh', 'owner-gates.test.mjs',
    'start-fresh-codex.sh', 'worktree-preconditions.sh', 'worktree-preconditions.test.mjs',
    'fresh-codex-task-worktree.test.mjs',
    // #1170: owner-gates.test.mjs and dispatch-audit.test.mjs were split; their fixtures and cases now live in these files.
    'dispatch-audit.helpers.mjs', 'dispatch-audit-freshness.test.mjs', 'dispatch-audit-adopt.test.mjs',
    'dispatch-audit-fallback.test.mjs',
    'owner-gates.helpers.mjs', 'owner-gates-preflight.test.mjs', 'owner-gates-rerun.test.mjs',
    'owner-gates-role.test.mjs', 'owner-gates-separation.test.mjs', 'owner-gates-scans.test.mjs'].map(f => `.agents/skills/mado-delegator/scripts/${f}`),
];
const personal = /\/(?:Users|home)\/(?!<)[A-Za-z0-9._-]+/;

test('#930 fix1 no file #930 adds or changes names a personal absolute home path', () => {
  const found = [];
  for (const rel of changed930) {
    for (const [i, line] of read(rel).split('\n').entries()) if (personal.test(line)) found.push(`${rel}:${i + 1}: ${line.trim()}`);
  }
  assert.deepEqual(found, [], 'write ~/… or a placeholder such as /Users/<name>/ instead');
  // The check itself: a real name is caught, a placeholder is not (samples built so this file passes its own scan).
  assert.match(`\`/${'Users'}/someone/.picsee/herdr\``, personal);
  assert.match(`/${'home'}/someone/x`, personal);
  assert.doesNotMatch('`/Users/<name>/.picsee/herdr`', personal);
  assert.doesNotMatch('~/.picsee/herdr/<auditor>/', personal);
});
