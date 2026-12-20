// #1170: ui-parity-pr-body-lint.mjs lane-input evidence, checker-change acknowledgements and #734 Device-Smoke inputs=.
// Split from ui-parity-pr-body-lint.test.mjs; the shared fixtures are in ui-parity-pr-body-lint.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, unlinkSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkGates, checkSmokeInputs } from './ui-parity-pr-body-lint.mjs';
import {
  assertLinkedGh, table, head, oldHead, codeSame, evidenceLink, evidenceMarker, completeGates, codeGateLanes,
  gatesGitFixture, assertCLIPass, assertCLIStale, checkerAck, checkerGitFixture, inputsHash, otherHash, smokeSha,
  smokeGates, smokeLine, hashAdapter, keyedAdapter
} from './ui-parity-pr-body-lint.helpers.mjs';

test('CLI guards transitive test assets, design files and perf fixtures for every code lane', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  const files = ['TestAssets/synthetic/landscape-3x2.png', 'design/picsee-ui-system/tokens/colors.css', 'scripts/perf/fixtures/signpost-messages.json'];
  let pairs = 0;
  for (const file of files) {
    git('checkout', '-q', '--detach', base);
    change(file);
    for (const lane of codeGateLanes) {
      assertCLIStale(run(lane, base), lane);
      assertCLIStale(run(lane, base, `CODE same ${codeSame}`), lane);
      pairs++;
    }
  }
  assert.equal(pairs, codeGateLanes.length * files.length);
});


test('CLI rejects tag tree and blob object evidence without peeling to an ancestor', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  git('tag', '-a', 'ancestor-tag', base, '-m', 'annotated ancestor');
  const objects = [git('rev-parse', 'ancestor-tag'), git('rev-parse', `${base}^{tree}`), git('rev-parse', `${base}:seed.txt`)];
  change('docs/notes.md');
  for (const object of objects) {
    for (const sha of [object, object.slice(0, 7)]) {
      assertCLIStale(run('package-tests', sha), 'package-tests');
      assertCLIPass(run('package-tests', sha, `CODE same ${codeSame}`));
    }
  }
});

test('CLI reuses coverage evidence after garden and docs commits', t => {
  const { base, change, run } = gatesGitFixture(t);
  change('docs/feature-ledger.md');
  change('docs/notes.md');
  for (const sha of [base, base.slice(0, 7), base.toUpperCase()]) assertCLIPass(run('package-coverage', sha));
});

test('CLI rejects coverage evidence after any declared coverage input changes', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  const files = ['App/Changed.swift', 'AppTests/Changed.swift', 'Packages/Changed.swift', 'UITests/Changed.swift',
    'project.yml', 'TestAssets/fixture.png', 'design/tokens.css', 'scripts/perf/fixtures/data.json',
    '.github/workflows/ci.yml', '.github/actions/xcode-setup/action.yml', 'scripts/ci/test.sh',
    'scripts/tdd/swift-lcov.sh', 'scripts/heavy-lock.sh', '.claude/tdd-guardian/config.json',
    '.agents/skills/mado-delegator/scripts/owner-gates.sh', '.agents/skills/mado-delegator/scripts/lcov-total.py'];
  for (const file of files) {
    git('checkout', '-q', '--detach', base);
    change(file);
    assertCLIStale(run('package-coverage', base), 'package-coverage');
    assertCLIStale(run('package-coverage', base, `CODE same ${codeSame}`), 'package-coverage');
  }
});

test('CLI checks the same lane inputs from a repository subdirectory', t => {
  const { repo, git, base, change, run } = gatesGitFixture(t);
  const cwd = join(repo, 'scripts/nested');
  mkdirSync(cwd, { recursive: true });
  change('Packages/Changed.swift');
  assertCLIStale(run('package-tests', base, 'recorded run', cwd), 'package-tests');
  git('checkout', '-q', '--detach', base);
  change('docs/notes.md');
  assertCLIPass(run('package-tests', base, 'recorded run', cwd));
});

test('CLI explains changed ancestor inputs even when Source contains CODE same', t => {
  const { base, change, run } = gatesGitFixture(t);
  change('Packages/Changed.swift');
  const result = run('package-tests', base, `CODE same ${codeSame}`);
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.ok(result.stderr.includes(`inputs changed since ${base}`), result.stderr);
  assert.doesNotMatch(result.stderr, /without CODE same/);
});

for (const [label, acknowledgement, reason] of [
  ['missing', () => '', /Checker-Change.*required/i],
  ['stale SHA', () => checkerAck(oldHead), /Checker-Change.*head SHA/i],
  ['short SHA', sha => checkerAck(sha.slice(0, 8)), /Checker-Change.*format/i],
  ['missing family', sha => checkerAck(sha, 'ledger'), /Checker-Change.*design/i],
  ['missing ledger family', sha => checkerAck(sha, 'design'), /Checker-Change.*ledger/i],
  ['missing audits field', sha => checkerAck(sha).split(' — audits:')[0], /Checker-Change.*format/i],
  ['tilde fenced example', sha => '~~~text\n' + checkerAck(sha) + '\n~~~', /Checker-Change.*required/i],
  ['empty rationale', sha => checkerAck(sha, 'ledger,design', ' '), /Checker-Change.*rationale/i],
  ['no audits', sha => checkerAck(sha, 'ledger,design', 'Update rules', ''), /Checker-Change.*audit/i],
  ['one audit', sha => checkerAck(sha, 'ledger,design', 'Update rules', 'gpt.md'), /Checker-Change.*audit/i],
  ['duplicate audits', sha => checkerAck(sha, 'ledger,design', 'Update rules', 'gpt.md,gpt.md'), /Checker-Change.*audit/i],
  ['placeholder audits', sha => checkerAck(sha, 'ledger,design', 'Update rules', 'TBD,none'), /Checker-Change.*audit/i],
  ['unknown family', sha => checkerAck(sha, 'ledger,design,other'), /Checker-Change.*famil/i],
  ['duplicate family', sha => checkerAck(sha, 'ledger,design,ledger'), /Checker-Change.*famil/i],
  ['duplicate lines', sha => checkerAck(sha) + '\n' + checkerAck(sha), /Checker-Change.*one|unique/i],
  ['fenced example', sha => '```text\n' + checkerAck(sha) + '\n```', /Checker-Change.*required/i],
  ['commented example', sha => '<!--\n' + checkerAck(sha) + '\n-->', /Checker-Change.*required/i],
]) {
  test(`checker-change CLI rejects ${label} acknowledgement`, t => {
    const f = checkerGitFixture(t);
    f.change('scripts/ledger/nested/rules.mjs');
    const sha = f.change('scripts/design/model.mjs');
    const result = f.run(acknowledgement(sha));
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.match(result.stderr, reason);
  });
}

test('checker-change CLI covers every changed family and allows either order and extra known family', t => {
  const f = checkerGitFixture(t);
  let sha = f.change('scripts/ledger/rules.mjs');
  assertCLIPass(f.run(checkerAck(sha, 'ledger')));
  assertCLIPass(f.run(checkerAck(sha, 'design,ledger')));
  sha = f.change('scripts/design/model.mjs');
  assertCLIPass(f.run(checkerAck(sha, 'design,ledger')));
  const missing = f.run(checkerAck(sha, 'ledger'));
  assert.equal(missing.status, 1, missing.stdout + missing.stderr);
  assert.match(missing.stderr, /Checker-Change.*design/);
  assertCLIPass(f.run(checkerAck(sha.toUpperCase(), 'ledger,design', 'Document changed rules', 'https://github.com/anzchy/picsee/pull/472#pullrequestreview-123,https://github.com/anzchy/picsee/pull/472#issuecomment-456')));
});

for (const refs of [
  '#471,#449', 'TBD.md,none.md', 'http://x,http://y',
  'a.md#r1,a.md#r2', 'a.md,./a.md', 'a.md,b.md',
  'https://github.com/anzchy/picsee/pull/0#issuecomment-1,https://github.com/anzchy/picsee/pull/472#issuecomment-0',
  '~/.mado/herdr/x-auditor/i471-audit.md,~/.mado/herdr/opus-auditor/i471-audit.md',
  'https://example.com/review/1,https://example.com/review/2',
  'https://github.com/anzchy/other/pull/472#issuecomment-1,https://github.com/anzchy/picsee/pull/472#issuecomment-2',
  'https://github.com/anzchy/picsee/pull/472,https://github.com/anzchy/picsee/issues/471',
  // #554: anzchy/mado is accepted with the same exact shape, and nothing looser.
  ...['https://github.com/anzchy/mado-foo/pull/472#issuecomment-1', 'https://github.com/other/mado/pull/472#issuecomment-1',
    'http://github.com/anzchy/mado/pull/472#issuecomment-1', 'https://github.com/anzchy/Mado/pull/472#issuecomment-1',
    'https://github.com/anzchy/mado/pull/472', 'https://github.com/anzchy/mado/issues/472#issuecomment-1',
    'https://github.com/anzchy/mado/pull/0#pullrequestreview-1', 'https://github.com/anzchy/mado/pull/472#issuecomment-0',
  ].map(bad => `${bad},https://github.com/anzchy/picsee/pull/472#issuecomment-2`),
  // After the rename both spellings name the same report.
  'https://github.com/anzchy/picsee/pull/472#issuecomment-1,https://github.com/anzchy/mado/pull/472#issuecomment-1',
  '~/.mado/herdr/gpt-auditor/i471-audit.md#r1,~/.mado/herdr/gpt-auditor/i471-audit.md#r2',
  '~/.mado/herdr/gpt-auditor/i471-audit.md,~/.mado/herdr/gpt-auditor/./i471-audit.md',
  ...['TBD', 'none', 'n/a', 'n-a', 'todo', 'x'].map(token =>
    `~/.mado/herdr/gpt-auditor/${token}-audit.md,~/.mado/herdr/opus-auditor/i471-audit.md`),
]) {
  test(`checker-change CLI rejects non-report or duplicate audit references ${refs}`, t => {
    const f = checkerGitFixture(t);
    const sha = f.change('scripts/ledger/rules.mjs');
    const result = f.run(checkerAck(sha, 'ledger', 'Update rules', refs));
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.match(result.stderr, /Checker-Change.*audit/i);
  });
}

test('checker-change CLI accepts normalized report paths and mixed report/review references', t => {
  const f = checkerGitFixture(t);
  const sha = f.change('scripts/ledger/rules.mjs');
  assertCLIPass(f.run(checkerAck(sha, 'ledger', 'Update rules',
    '~/.mado/herdr/gpt-auditor/./i471-audit2.md#r1,~/.mado/herdr/opus-auditor/i471-confirm-fix1.md')));
  assertCLIPass(f.run(checkerAck(sha, 'ledger', 'Update rules',
    '~/.mado/herdr/gpt-auditor/i471-audit.md,https://github.com/anzchy/picsee/pull/472#pullrequestreview-123')));
});

test('checker-change CLI accepts anzchy/mado PR review and comment references (#554)', t => {
  const f = checkerGitFixture(t);
  const sha = f.change('scripts/ledger/rules.mjs');
  assertCLIPass(f.run(checkerAck(sha, 'ledger', 'Update rules',
    'https://github.com/anzchy/mado/pull/560#pullrequestreview-123,https://github.com/anzchy/mado/pull/560#issuecomment-456')));
  assertCLIPass(f.run(checkerAck(sha, 'ledger', 'Update rules',
    'https://github.com/anzchy/picsee/pull/472#pullrequestreview-123,https://github.com/anzchy/mado/pull/560#issuecomment-456')));
  assertCLIPass(f.run(checkerAck(sha, 'ledger', 'Update rules',
    '~/.mado/herdr/gpt-auditor/i554-audit.md,https://github.com/anzchy/mado/pull/560#pullrequestreview-7')));
});

test('checker-change CLI ignores fenced unclosed comments before a real acknowledgement', t => {
  const f = checkerGitFixture(t);
  const sha = f.change('scripts/ledger/rules.mjs');
  const ack = checkerAck(sha, 'ledger');
  assertCLIPass(f.run(ack));
  for (const fence of ['```', '~~~']) {
    assertCLIPass(f.run(`${fence}html\n<!--\n${fence}\n${ack}`));
    const hidden = f.run(`${fence}text\n${ack}\n${fence}`);
    assert.equal(hidden.status, 1, hidden.stdout + hidden.stderr);
    assert.match(hidden.stderr, /Checker-Change.*required/i);
  }
  for (const end of ['', '\n-->']) {
    const hidden = f.run(`<!--\n${ack}${end}`);
    assert.equal(hidden.status, 1, hidden.stdout + hidden.stderr);
    assert.match(hidden.stderr, /Checker-Change.*required/i);
  }
});

for (const [label, change, reason] of [
  ['separator-only rationale', sha => checkerAck(sha, 'ledger', '— — —'), /rationale/i],
  ['mixed separator rationale', sha => checkerAck(sha, 'ledger', '- – —'), /rationale/i],
  ['no space after first delimiter', sha => checkerAck(sha, 'ledger').replace('— Update', '—Update'), /format/i],
  ['no space before first delimiter', sha => checkerAck(sha, 'ledger').replace('ledger —', 'ledger—'), /format/i],
  ['no space before second delimiter', sha => checkerAck(sha, 'ledger').replace('rules —', 'rules—'), /format/i],
  ['no space after second delimiter', sha => checkerAck(sha, 'ledger').replace('— audits:', '—audits:'), /format/i],
]) {
  test(`checker-change CLI rejects ${label}`, t => {
    const f = checkerGitFixture(t);
    const sha = f.change('scripts/ledger/rules.mjs');
    const result = f.run(change(sha));
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.match(result.stderr, reason);
  });
}

test('non-checker CLI needs no acknowledgement and permits a stray acknowledgement', t => {
  const f = checkerGitFixture(t);
  for (const file of ['docs/notes.md', 'scripts/ledger-extra/tool.mjs', 'scripts/design-check.mjs']) {
    f.change(file);
    assertCLIPass(f.run(''));
    assertCLIPass(f.run('Checker-Change: old note'));
  }
});

test('checker-change CLI includes deletions and renames across family boundaries', t => {
  const f = checkerGitFixture(t);
  f.change('scripts/ledger/rules.mjs');
  f.git('branch', '-f', 'base', 'HEAD');
  f.git('rm', 'scripts/ledger/rules.mjs');
  f.git('commit', '-qm', 'delete checker');
  assert.equal(f.run('').status, 1);
  assertCLIPass(f.run(checkerAck(f.git('rev-parse', 'HEAD'), 'ledger')));
  f.git('checkout', '-q', '--detach', 'base');
  mkdirSync(join(f.repo, 'scripts/design'), { recursive: true });
  f.git('mv', 'scripts/ledger/rules.mjs', 'scripts/design/rules.mjs');
  f.git('commit', '-qm', 'move checker');
  const sha = f.git('rev-parse', 'HEAD');
  assert.equal(f.run(checkerAck(sha, 'design')).status, 1);
  assertCLIPass(f.run(checkerAck(sha)));
});

for (const family of ['ledger', 'design']) {
  test(`checker-change CLI matches exact ${family} path and head transitions`, t => {
    const f = checkerGitFixture(t);
    let sha = f.change(`scripts/${family}`);
    assert.equal(f.run('').status, 1);
    assertCLIPass(f.run(checkerAck(sha, family)));
    const previous = sha;
    sha = f.change('docs/later.md');
    assert.equal(f.run(checkerAck(previous, family)).status, 1);
    assertCLIPass(f.run(checkerAck(sha, family)));
  });
}

for (const file of ['scripts/ledger/é.mjs', 'scripts/design/line\nbreak.mjs']) {
  test(`checker-change CLI detects Git-quoted path ${JSON.stringify(file)}`, t => {
    const f = checkerGitFixture(t);
    const sha = f.change(file);
    const result = f.run('');
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.match(result.stderr, /Checker-Change.*required/);
    assertCLIPass(f.run(checkerAck(sha)));
  });
}

test('checker-change CLI detects file-to-symlink type changes', t => {
  const f = checkerGitFixture(t);
  const file = 'scripts/ledger/rules.mjs';
  f.change(file);
  f.git('branch', '-f', 'base', 'HEAD');
  unlinkSync(join(f.repo, file));
  symlinkSync('../replacement.mjs', join(f.repo, file));
  f.git('add', file);
  f.git('commit', '-qm', 'replace checker with symlink');
  const result = f.run('');
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Checker-Change.*required/);
  assertCLIPass(f.run(checkerAck(f.git('rev-parse', 'HEAD'), 'ledger')));
});

test('issue 734 Device-Smoke PASS inputs= equal to the head App-inputs hash carries over a stale smoke SHA', () => {
  const calls = [];
  assert.deepEqual(checkGates(smokeGates() + smokeLine(), head, hashAdapter(inputsHash, calls)), { ok: true });
  assert.deepEqual(calls, [head, smokeSha], 'the hash must be computed for the PR head and the smoked commit');
  assert.deepEqual(checkGates(smokeGates(head.slice(0, 8)) + smokeLine(head.slice(0, 8)), head, hashAdapter(inputsHash)), { ok: true });
});

test('issue 734 Device-Smoke inputs= different from the head hash refuses with one reason, also at the head SHA', () => {
  for (const sha of [smokeSha, head.slice(0, 8)]) {
    const result = checkGates(smokeGates(sha) + smokeLine(sha), head, hashAdapter(otherHash));
    assert.equal(result.ok, false);
    assert.equal(result.reason, `Device-Smoke inputs=${inputsHash} differs from the PR head App inputs ${otherHash}; redo the smoke for the changed paths`);
  }
});

test('issue 734 Device-Smoke inputs= fails closed when the head hash cannot be computed', () => {
  for (const git of [hashAdapter(new Error('unknown commit')), hashAdapter(undefined), hashAdapter('not-a-hash'), {}, undefined]) {
    const result = checkGates(smokeGates() + smokeLine(), head, git);
    assert.equal(result.ok, false);
    assert.match(result.reason, /^Device-Smoke inputs= could not be compared: App-inputs hash of the PR head not computed/);
  }
});

test('issue 734 Device-Smoke inputs= must be one 64-hex hash on a PASS line', () => {
  for (const inputs of ['inputs=abc123', `inputs=${inputsHash.toUpperCase()}`, `inputs=${inputsHash}0`, `inputs=${inputsHash} inputs=${inputsHash}`, 'inputs=']) {
    const result = checkGates(smokeGates() + smokeLine(smokeSha, inputs), head, hashAdapter(inputsHash));
    assert.equal(result.ok, false, inputs);
    assert.match(result.reason, /Device-Smoke inputs= needs one 64-hex App-inputs hash/, inputs);
  }
  const notVerified = completeGates().replace('| device-smoke | N/A | — | no user-visible change |', `| device-smoke | NOT VERIFIED | ${smokeSha} | pending |`) +
    `\nDevice-Smoke: NOT VERIFIED ${smokeSha} run=i734d1 inputs=${inputsHash} — pending\n`;
  assert.match(checkGates(notVerified, head, hashAdapter(inputsHash)).reason, /inputs= belongs on a Device-Smoke PASS line/);
});

test('issue 734 a stale Device-Smoke PASS without inputs= keeps the CODE same rule', () => {
  assert.match(checkGates(smokeGates() + smokeLine(smokeSha, ''), head, hashAdapter(inputsHash)).reason,
    /device-smoke PASS has a stale head without CODE same evidence/);
  assert.deepEqual(checkGates(smokeGates(smokeSha, `rebase-verify CODE same ${codeSame}`) + smokeLine(smokeSha, ''), head), { ok: true });
});

test('issue 734 App-touching PR refuses a Device-Smoke PASS without inputs=; tooling-only keeps the head-SHA form', () => {
  const oldForm = `Device-Smoke: PASS ${smokeSha} run=i734d1 — changed path\n`;
  for (const file of ['App/UI/Canvas.swift', 'Packages/MadoKit/Sources/MadoCore/Item.swift', 'project.yml',
    'App/Resources/Localizable.xcstrings', 'App/Mado.entitlements', '.github/actions/xcode-setup/action.yml']) {
    const result = checkSmokeInputs(oldForm, ['docs/notes.md', file]);
    assert.equal(result.ok, false, file);
    assert.equal(result.reason, 'App inputs changed; Device-Smoke PASS needs inputs=<hash> from scripts/ci/app-inputs-hash.mjs (the head-SHA form is only for tooling-only PRs)', file);
  }
  for (const files of [['scripts/agents/x.mjs'], ['docs/a.md', '.agents/skills/mado-delegator/SKILL.md'], []]) {
    assert.deepEqual(checkSmokeInputs(oldForm, files), { ok: true }, files.join(','));
  }
  const appFiles = ['App/UI/Canvas.swift'];
  assert.deepEqual(checkSmokeInputs(`Device-Smoke: PASS ${smokeSha} run=i734d1 inputs=${inputsHash} — changed path\n`, appFiles), { ok: true });
  assert.deepEqual(checkSmokeInputs('Device-Smoke: n/a — no user-visible change\n', appFiles), { ok: true });
  assert.deepEqual(checkSmokeInputs(`Device-Smoke: NOT VERIFIED ${smokeSha} run=i734d1 — pending\n`, appFiles), { ok: true });
  assert.deepEqual(checkSmokeInputs('## Summary\n', appFiles), { ok: true });
  assert.deepEqual(checkSmokeInputs('```\n' + oldForm + '```\n', appFiles), { ok: true }, 'a fenced example is not the smoke line');
});

test('issue 734 CLI compares inputs= with the real App-inputs hash of the PR head', t => {
  const repo = mkdtempSync(join(tmpdir(), 'mado-smoke-inputs-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' }).trim();
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, '.github/actions/xcode-setup'), { recursive: true });
  writeFileSync(join(repo, '.github/actions/xcode-setup/action.yml'),
    "run: |\n  grep -Fx 'Xcode 26.6' v.txt\n  grep -Fx 'Build version 17F113' v.txt\n  grep -Fx 'Version: 2.44.1' g.txt\n");
  writeFileSync(join(repo, 'README.md'), 'base\n');
  git('add', '.');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  mkdirSync(join(repo, 'App'));
  writeFileSync(join(repo, 'App/Canvas.swift'), 'struct Canvas {}\n');
  git('add', 'App/Canvas.swift');
  git('commit', '-qm', 'App change');
  const smokeHead = git('rev-parse', 'HEAD');
  const hashScript = fileURLToPath(new URL('../ci/app-inputs-hash.mjs', import.meta.url));
  const smokeHash = execFileSync(process.execPath, [hashScript, '--rev', smokeHead], { cwd: repo, encoding: 'utf8' }).trim();
  writeFileSync(join(repo, 'README.md'), 'docs after the smoke\n');
  git('commit', '-qam', 'docs only');
  const bin = join(repo, 'bin');
  mkdirSync(bin);
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin, 'gh'), `#!${process.execPath}\nconsole.log(JSON.stringify({body:process.env.GH_BODY}));\n`, { mode: 0o755 });
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-body.cjs', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-body.cjs');
  const body = join(repo, 'body.md');
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const lint = smoke => {
    const currentHead = git('rev-parse', 'HEAD');
    const gates = completeGates(currentHead).replace('| device-smoke | N/A | — | no user-visible change |',
      `| device-smoke | PASS | ${smokeHead.slice(0, 8)} | device run i734d1 |`);
    writeFileSync(body, `${table}\n${gates}\n${smoke}\n${evidenceLink(734)}\n`);
    return spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body],
      { cwd: repo, encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, GH_BODY: evidenceMarker(currentHead) } });
  };
  const line = inputs => `Device-Smoke: PASS ${smokeHead.slice(0, 8)} run=i734d1${inputs} — changed path`;
  const carried = lint(line(` inputs=${smokeHash}`));
  assert.equal(carried.status, 0, carried.stdout + carried.stderr);
  const different = lint(line(` inputs=${'e'.repeat(64)}`));
  assert.equal(different.status, 1, different.stdout + different.stderr);
  assert.match(different.stderr, /differs from the PR head App inputs/);
  const oldForm = lint(line(''));
  assert.equal(oldForm.status, 1, oldForm.stdout + oldForm.stderr);
  assert.match(oldForm.stderr, /Device-Smoke PASS needs inputs=<hash>/);
  writeFileSync(join(repo, 'App/Canvas.swift'), 'struct Canvas { let id = 1 }\n');
  git('commit', '-qam', 'App change after the smoke');
  const stale = lint(line(` inputs=${smokeHash}`));
  assert.equal(stale.status, 1, stale.stdout + stale.stderr);
  assert.match(stale.stderr, /differs from the PR head App inputs/);
  git('rm', '-q', '.github/actions/xcode-setup/action.yml');
  git('commit', '-qm', 'drop the pin');
  const noPin = lint(line(` inputs=${smokeHash}`));
  assert.equal(noPin.status, 1, noPin.stdout + noPin.stderr);
  assert.match(noPin.stderr, /could not be compared: App-inputs hash of the PR head not computed/);
});

test('issue 734 inputs= counts only before the reason separator, and a lowercase pass is still a PASS', () => {
  const inReason = sha => `\nDevice-Smoke: PASS ${sha} run=i734d1 — reason mentions inputs=abc\n`;
  assert.deepEqual(checkGates(smokeGates(head.slice(0, 8)) + inReason(head.slice(0, 8)), head), { ok: true });
  assert.match(checkSmokeInputs(inReason(smokeSha), ['App/UI/Canvas.swift']).reason, /needs inputs=<hash>/);
  assert.match(checkSmokeInputs(`Device-Smoke: pass ${smokeSha} run=i734d1 — changed path\n`, ['App/UI/Canvas.swift']).reason,
    /needs inputs=<hash>/);
});

test('issue 734 fix1 a forged inputs= (the head hash next to an older smoke SHA) is refused', () => {
  const result = checkGates(smokeGates() + smokeLine(smokeSha, `inputs=${inputsHash}`), head,
    keyedAdapter({ [head]: inputsHash, [smokeSha]: otherHash }));
  assert.equal(result.ok, false);
  assert.equal(result.reason, `Device-Smoke inputs=${inputsHash} is not the App-inputs hash of the smoked commit ${smokeSha} (${otherHash}); redo the smoke`);
});

test('issue 734 fix1 an unknown or unavailable smoke SHA fails closed and says to fetch or deepen', () => {
  for (const hashes of [{ [head]: inputsHash }, { [head]: inputsHash, [smokeSha]: new Error('not a commit') },
    { [head]: inputsHash, [smokeSha]: 'not-a-hash' }]) {
    const result = checkGates(smokeGates() + smokeLine(), head, keyedAdapter(hashes));
    assert.equal(result.ok, false);
    assert.match(result.reason, new RegExp(`^Device-Smoke ${smokeSha}: App-inputs hash of the smoked commit not computed; fetch that commit or deepen the clone \\(fetch-depth: 0\\) and retry`));
  }
});

test('issue 734 fix1 the claim must equal both hashes; a smoke at the head is hashed once', () => {
  assert.deepEqual(checkGates(smokeGates() + smokeLine(), head, keyedAdapter({ [head]: inputsHash, [smokeSha]: inputsHash })), { ok: true });
  assert.match(checkGates(smokeGates() + smokeLine(), head, keyedAdapter({ [head]: otherHash, [smokeSha]: inputsHash })).reason,
    /differs from the PR head App inputs/);
  const calls = [];
  const atHead = head.slice(0, 8);
  assert.deepEqual(checkGates(smokeGates(atHead) + smokeLine(atHead), head, hashAdapter(inputsHash, calls)), { ok: true });
  assert.deepEqual(calls, [head]);
});

test('issue 734 fix1 CLI refuses the forged body and a bogus smoke SHA against real hashes', t => {
  const repo = mkdtempSync(join(tmpdir(), 'mado-smoke-forged-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' }).trim();
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, '.github/actions/xcode-setup'), { recursive: true });
  writeFileSync(join(repo, '.github/actions/xcode-setup/action.yml'),
    "run: |\n  grep -Fx 'Xcode 26.6' v.txt\n  grep -Fx 'Build version 17F113' v.txt\n  grep -Fx 'Version: 2.44.1' g.txt\n");
  writeFileSync(join(repo, 'README.md'), 'base\n');
  git('add', '.');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  mkdirSync(join(repo, 'App'));
  writeFileSync(join(repo, 'App/Canvas.swift'), 'struct Canvas {}\n');
  git('add', 'App/Canvas.swift');
  git('commit', '-qm', 'smoked App');
  const smoked = git('rev-parse', 'HEAD');
  writeFileSync(join(repo, 'App/Canvas.swift'), 'struct Canvas { let id = 1 }\n');
  git('commit', '-qam', 'App change after the smoke');
  const current = git('rev-parse', 'HEAD');
  const hashScript = fileURLToPath(new URL('../ci/app-inputs-hash.mjs', import.meta.url));
  const headHash = execFileSync(process.execPath, [hashScript, '--rev', current], { cwd: repo, encoding: 'utf8' }).trim();
  const bin = join(repo, 'bin');
  mkdirSync(bin);
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin, 'gh'), `#!${process.execPath}\nconsole.log(JSON.stringify({body:process.env.GH_BODY}));\n`, { mode: 0o755 });
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-body.cjs', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-body.cjs');
  const body = join(repo, 'body.md');
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const lint = sha => {
    const gates = completeGates(current).replace('| device-smoke | N/A | — | no user-visible change |',
      `| device-smoke | PASS | ${sha} | device run i734d1 |`);
    writeFileSync(body, `${table}\n${gates}\nDevice-Smoke: PASS ${sha} run=i734d1 inputs=${headHash} — changed path\n${evidenceLink(734)}\n`);
    return spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body],
      { cwd: repo, encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, GH_BODY: evidenceMarker(current) } });
  };
  const forged = lint(smoked.slice(0, 8));
  assert.equal(forged.status, 1, forged.stdout + forged.stderr);
  assert.match(forged.stderr, /is not the App-inputs hash of the smoked commit/);
  const bogus = lint('deadbee');
  assert.equal(bogus.status, 1, bogus.stdout + bogus.stderr);
  assert.match(bogus.stderr, /fetch that commit or deepen the clone/);
  const honest = lint(current.slice(0, 8));
  assert.equal(honest.status, 0, honest.stdout + honest.stderr);
});
