// #1170 (#1145): the shared fixtures of the ui-parity-pr-body-lint tests, moved unchanged from
// ui-parity-pr-body-lint.test.mjs. The two parts, ui-parity-pr-body-lint.test.mjs and ui-parity-pr-body-lint-inputs.test.mjs,
// each run as their own process (68.3 s as one file).
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, symlinkSync, lstatSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkGates, checkMadoVerifyEvidence, checkJourneySync } from './ui-parity-pr-body-lint.mjs';

export function assertLinkedGh(bin, fixture) {
  if (process.env.MADO_PARITY_FRESH_GH === '1') return;
  const executable = join(bin, 'gh');
  assert.equal(lstatSync(executable).isSymbolicLink(), true, `${fixture}: fake gh must be linked`);
  assert.equal(realpathSync(executable), fileURLToPath(new URL(`./fixtures/${fixture}`, import.meta.url)));
  assert.match(execFileSync('git', ['ls-files', '-s', '--', `scripts/agents/fixtures/${fixture}`],
    { cwd: fileURLToPath(new URL('../../', import.meta.url)), encoding: 'utf8' }), /^100755 /);
}

export const journeyPath = 'design/prototypes/picsee-browser/states/journeys.html';
export const statePath = 'design/prototypes/picsee-browser/states/capture-bar.html';
export const stringsPath = 'App/Resources/Localizable.xcstrings';
export const catalog = {states: [{file: 'capture-bar.html'}]};
export const journeyHtml = "{ id: 'J5', name: 'Capture' }";
export const updated = 'Journey-Sync: updated J5, states/capture-bar.html — explained the changed capture path';
export const na = 'Journey-Sync: n/a (internal-refactor) — This only rearranges private helpers.';
export const journey = (body, files, diff = '', before = {}, after = {}) =>
  checkJourneySync(body, files, diff, before, after, catalog, journeyHtml);
export const appDiff = (path, line) => `diff --git a/${path} b/${path}\n+++ b/${path}\n@@ -0,0 +1 @@\n${line}\n`;

export function journeyCliFixture(t) {
  const repo = mkdtempSync(join(tmpdir(), 'journey-cli-'));
  t.after(() => rmSync(repo, {recursive:true, force:true}));
  const git = (...args) => execFileSync('git', args, {cwd:repo, encoding:'utf8'}).trim();
  const write = (file, value) => { mkdirSync(join(repo, file, '..'), {recursive:true}); writeFileSync(join(repo, file), value); };
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid'); git('config', 'user.name', 'Test');
  write(stringsPath, JSON.stringify({strings:{Save:{localizations:{en:{stringUnit:{value:'Save'}}}}}}));
  write(journeyPath, journeyHtml);
  write('design/prototypes/picsee-browser/states/manifest.json', JSON.stringify(catalog));
  write('README.md', 'base\n');
  git('add', stringsPath, journeyPath, 'design/prototypes/picsee-browser/states/manifest.json', 'README.md');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  const bin = join(repo, 'bin'); mkdirSync(bin);
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin, 'gh'), `#!${process.execPath}\nconsole.log(JSON.stringify({body:process.env.GH_BODY}));\n`, {mode:0o755});
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-body.cjs', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-body.cjs');
  const body = join(repo, 'body.md');
  const run = (declaration, cwd = repo) => {
    const sha = git('rev-parse', 'HEAD');
    writeFileSync(body, `${table}\nDevice-Smoke: n/a — test fixture\n${completeGates(sha)}\n${evidenceLink(321)}\n${declaration}\n`);
    return spawnSync(process.execPath,
      [fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url)), '--base', 'base', '--body-file', body, '--expect', sha],
      {cwd, encoding:'utf8', env:{...process.env, PATH:`${bin}:${process.env.PATH}`, GH_BODY:evidenceMarker(sha)}});
  };
  return {repo, git, write, run};
}

export const uiFiles = ['App/UI/InspectorPlaceholder.swift', 'App/Commands/CommandMenu.swift', 'Packages/MadoKit/Sources/MadoMacUI/States/ViewerStateHost.swift'];
export const table = '## UI-Parity\n\n| State | Design | Assertion | Status |\n|---|---|---|---|\n| Empty | abc | test | AUTO-PASS |\n';
export const head = '3de39c6012345678901234567890123456789012';
export const oldHead = 'a'.repeat(40);
export const codeSame = 'b'.repeat(40);
export const evidenceLink = id => `https://github.com/anzchy/mado/issues/766#issuecomment-${id}`;
export const evidenceMarker = sha => `<!-- mado-verify issue=766 task=i766h2 head=${sha} -->`;
export const evidenceCheck = (body, files, comments, expected = head) =>
  checkMadoVerifyEvidence(body, files, expected, url => {
    const value = comments[url];
    if (value instanceof Error) throw value;
    return value;
  });
export const gatesTable = rows => `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${rows.join('\n')}\n`;
export const completeGates = (currentHead = head) => {
  const sha = currentHead.slice(0, 8);
  return gatesTable([
    `| package-tests | PASS | ${sha} | owner-gates swift=0 |`,
    `| package-coverage | PASS | ${sha} | owner-gates lcov=0 |`,
    `| app-tests | PASS | ${sha} | CI App tests |`,
    `| unsigned-build | PASS | ${sha} | CI Walking skeleton |`,
    `| node-tooling | PASS | ${sha} | owner-gates node=0 |`,
    `| ledger | PASS | ${sha} | owner-gates ledger=0 |`,
    `| diff-check | PASS | ${sha} | owner-gates diffcheck=0 |`,
    `| design-check | PASS | ${sha} | owner-gates design=0 |`,
    '| audit | N/A | — | tooling-only change |',
    '| device-smoke | N/A | — | no user-visible change |',
  ]);
};

export function assertGatesRejectedByAPIAndCLI(t, fixture, reason) {
  const direct = checkGates(fixture(head), head);
  const repo = mkdtempSync(join(tmpdir(), 'picsee-gates-layout-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' });
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, 'scripts'), { recursive: true });
  writeFileSync(join(repo, 'scripts/check.py'), 'print("base")\n');
  git('add', 'scripts/check.py');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  writeFileSync(join(repo, 'scripts/check.py'), 'print("head")\n');
  git('add', 'scripts/check.py');
  git('commit', '-qm', 'head');
  const body = join(repo, 'body.md');
  writeFileSync(body, fixture(git('rev-parse', 'HEAD').trim()));
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const cli = spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body], { cwd: repo, encoding: 'utf8' });
  assert.equal(direct.ok, false, 'checkGates accepted contradictory evidence');
  assert.match(direct.reason, reason);
  assert.equal(cli.status, 1, cli.stdout + cli.stderr);
  assert.match(cli.stderr, reason);
}

export function assertGatesAcceptedByAPIAndCLI(t, fixture) {
  const direct = checkGates(fixture(head), head);
  const repo = mkdtempSync(join(tmpdir(), 'picsee-gates-layout-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' });
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, 'scripts'), { recursive: true });
  writeFileSync(join(repo, 'scripts/check.py'), 'print("base")\n');
  git('add', 'scripts/check.py');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  writeFileSync(join(repo, 'scripts/check.py'), 'print("head")\n');
  git('add', 'scripts/check.py');
  git('commit', '-qm', 'head');
  const body = join(repo, 'body.md');
  writeFileSync(body, fixture(git('rev-parse', 'HEAD').trim()));
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const cli = spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body], { cwd: repo, encoding: 'utf8' });
  assert.equal(direct.ok, true, direct.reason);
  assert.equal(cli.status, 0, cli.stdout + cli.stderr);
  assert.match(cli.stdout, /UI-Parity PR body: PASS/);
}

export const codeGateLanes = ['package-tests', 'package-macui-tests', 'app-tests', 'unsigned-build', 'walking-skeleton'];
export const staleGate = (lane, sha = oldHead, source = 'recorded run', currentHead = head) => {
  const row = `| ${lane} | PASS | ${sha} | ${source} |`;
  const body = completeGates(currentHead);
  return body.includes(`| ${lane} |`)
    ? body.replace(new RegExp(`^\\| ${lane} \\|.*$`, 'm'), row)
    : body + row + '\n';
};
export const staleFailure = lane => ({ ok: false, reason: `${lane} PASS has a stale head without CODE same evidence` });
export const changedPathsAdapter = changed => ({
  isAncestor: () => true,
  inputsChanged: (_sha, _head, inputs) => inputs.some(input => changed.some(file => input === '.' || file === input || file.startsWith(input))),
});

export function gatesGitFixture(t) {
  const repo = mkdtempSync(join(tmpdir(), 'picsee-gates-ancestor-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  const change = file => {
    const segments = file.split('/');
    if (segments.length > 1) mkdirSync(join(repo, ...segments.slice(0, -1)), { recursive: true });
    writeFileSync(join(repo, file), `changed ${file}\n`);
    git('add', file);
    git('commit', '-qm', `change ${file}`);
    return git('rev-parse', 'HEAD');
  };
  const base = change('seed.txt');
  git('branch', 'base');
  const run = (lane, sha, source = 'recorded run', cwd = repo) => {
    const body = join(repo, 'body.md');
    writeFileSync(body, table + '\n' + staleGate(lane, sha, source, git('rev-parse', 'HEAD')) + '\nDevice-Smoke: n/a — test fixture\n');
    const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
    return spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body], { cwd, encoding: 'utf8' });
  };
  return { repo, git, change, base, run };
}
export const assertCLIPass = result => {
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /UI-Parity PR body: PASS/);
};
export const assertCLIStale = (result, lane) => {
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.ok(result.stderr.includes(`${lane} PASS has a stale head`), result.stderr);
};

export const checkerAck = (sha, families = 'ledger,design', rationale = 'Update checker rules', audits = '~/.mado/herdr/gpt-auditor/i471-audit.md,~/.mado/herdr/opus-auditor/i471-confirm.md') =>
  `Checker-Change: ${sha} families=${families} — ${rationale} — audits: ${audits}`;

export function checkerGitFixture(t) {
  const f = gatesGitFixture(t);
  const run = acknowledgement => {
    const sha = f.git('rev-parse', 'HEAD');
    const body = join(f.repo, 'body.md');
    writeFileSync(body, completeGates(sha) + '\n' + acknowledgement + '\n');
    const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
    return spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body], { cwd: f.repo, encoding: 'utf8' });
  };
  return { ...f, run };
}

// Issue 734: the device smoke verdict follows the App build inputs. `inputs=<hash>` on a PASS line is compared with the
// App-inputs hash of the PR head through the adapter's appInputsHash boundary (stubbed here; the real one in the CLI
// test below).
export const inputsHash = 'c'.repeat(64);
export const otherHash = 'd'.repeat(64);
export const smokeSha = oldHead.slice(0, 8);
export const smokeGates = (sha = smokeSha, source = 'device run i734') => completeGates()
  .replace('| device-smoke | N/A | — | no user-visible change |', `| device-smoke | PASS | ${sha} | ${source} |`);
export const smokeLine = (sha = smokeSha, inputs = `inputs=${inputsHash}`) =>
  `\nDevice-Smoke: PASS ${sha} run=i734d1 ${inputs} — changed path\n`;
export const hashAdapter = (value, calls = []) => ({
  appInputsHash: rev => { calls.push(rev); if (value instanceof Error) throw value; return value; },
});

// Issue 734 fix round 1 (audit F1): inputs= is bound to the smoked commit. The lint hashes the SHA on the Device-Smoke
// line too; the claim must equal that hash and the head's.
export const keyedAdapter = hashes => ({
  appInputsHash: rev => {
    if (!Object.hasOwn(hashes, rev)) throw Error(`SHA must uniquely name a commit object: ${rev}`);
    if (hashes[rev] instanceof Error) throw hashes[rev];
    return hashes[rev];
  },
});
