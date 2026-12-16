import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { SIGNING_ENVIRONMENT, SIGNING_SECRETS, checkWorkflow, checkWorkflowDir, scanWorkflow } from './signing-environment.mjs';

const here = new URL('.', import.meta.url).pathname;
const script = join(here, 'signing-environment.mjs');
const fixtures = join(here, 'fixtures/signing-environment');
const read = (file) => readFileSync(file, 'utf8');
const problems = (text) => checkWorkflow(text, 'w.yml').map(({ job, secret, problem }) => ({ job, secret, problem }));
const job = (id, lines, indent = '    ') => `  ${id}:\n${lines.map((line) => indent + line).join('\n')}\n`;
const workflow = (...jobs) => `name: t\non: push\njobs:\n${jobs.join('')}`;
const secretStep = (name, form = `secrets.${name}`) => [
  'runs-on: macos-26', 'steps:', '  - env:', `      ${name}: \${{ ${form} }}`, '    run: echo x'];

test('the six signing secrets and the environment name are the ones the issue names', () => {
  assert.equal(SIGNING_ENVIRONMENT, 'release-signing');
  assert.deepEqual([...SIGNING_SECRETS].sort(), ['APPLE_APP_SPECIFIC_PASSWORD', 'APPLE_ID', 'DEVELOPER_ID_P12_BASE64',
    'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY']);
});

test('failing first: the fixture with a signing secret in a job without the environment fails', () => {
  const found = checkWorkflow(read(join(fixtures, 'bad/secret-without-environment.yml')), 'bad.yml');
  assert.deepEqual(found.map(({ file, line, job, secret, problem }) => ({ file, line, job, secret, problem })),
    [{ file: 'bad.yml', line: 13, job: 'sign', secret: 'APPLE_ID', problem: 'secret-without-environment' }]);
});

test('the fixture whose signing jobs declare the environment passes', () => {
  assert.deepEqual(checkWorkflow(read(join(fixtures, 'good/release-signing.yml')), 'good.yml'), []);
});

test('the scanner reads job ids, their own environment and the signing secrets each job references', () => {
  const scan = scanWorkflow(read(join(fixtures, 'good/release-signing.yml')));
  assert.deepEqual(scan.jobs.map(({ id, line, environment, secrets }) => ({ id, line, environment, secrets })), [
    { id: 'checks', line: 6, environment: null, secrets: [] },
    { id: 'sign', line: 12, environment: 'release-signing', secrets: ['DEVELOPER_ID_P12_BASE64', 'SPARKLE_ED_PRIVATE_KEY'] },
    { id: 'notarise', line: 29, environment: 'release-signing', secrets: ['APPLE_ID'] },
  ]);
  assert.deepEqual(scan.outside, []);
});

for (const secret of SIGNING_SECRETS) {
  test(`${secret} without the environment fails; with it, passes`, () => {
    assert.deepEqual(problems(workflow(job('a', secretStep(secret)))),
      [{ job: 'a', secret, problem: 'secret-without-environment' }]);
    assert.deepEqual(problems(workflow(job('a', ['environment: release-signing', ...secretStep(secret)]))), []);
  });
}

test('bracket, quoted and lower-case references count; other secrets do not', () => {
  for (const form of ["secrets['KEYCHAIN_PASSWORD']", 'secrets["KEYCHAIN_PASSWORD"]', 'secrets.keychain_password',
    "secrets[ 'Keychain_Password' ]", 'secrets . KEYCHAIN_PASSWORD']) {
    assert.deepEqual(problems(workflow(job('a', secretStep('X', form)))),
      [{ job: 'a', secret: 'KEYCHAIN_PASSWORD', problem: 'secret-without-environment' }], form);
  }
  for (const form of ['secrets.GITHUB_TOKEN', 'secrets.APPLE_ID_HINT', 'secrets.MY_APPLE_ID', 'vars.APPLE_ID', 'env.APPLE_ID']) {
    assert.deepEqual(problems(workflow(job('a', secretStep('X', form)))), [], form);
  }
});

test('a dynamic secrets lookup or the whole secrets context counts as every signing secret', () => {
  for (const form of ['toJSON(secrets)', 'secrets[inputs.name]', "secrets[format('{0}', inputs.name)]"]) {
    const found = problems(workflow(job('a', secretStep('X', form))));
    assert.deepEqual(found.map((f) => f.secret).sort(), [...SIGNING_SECRETS].sort(), form);
    assert.ok(found.every((f) => f.problem === 'secret-without-environment'), form);
  }
});

test('another environment name, an expression or a nested key is not the release-signing environment', () => {
  for (const env of [['environment: github-pages'], ['environment: release-signing-old'], ['environment: ${{ inputs.env }}'],
    ['environment:', '  name: staging'], ['environment: { name: staging }']]) {
    assert.deepEqual(problems(workflow(job('a', [...env, ...secretStep('APPLE_ID')]))),
      [{ job: 'a', secret: 'APPLE_ID', problem: 'secret-without-environment' }], env.join(' / '));
  }
  // `environment:` under a step's `with:` belongs to the step, not to the job.
  const nested = ['runs-on: x', 'steps:', '  - uses: some/action@v1', '    with:', '      environment: release-signing',
    '    env:', '      APPLE_ID: ${{ secrets.APPLE_ID }}', '    run: echo'];
  assert.deepEqual(problems(workflow(job('a', nested))), [{ job: 'a', secret: 'APPLE_ID', problem: 'secret-without-environment' }]);
});

test('every accepted spelling of the environment is the release-signing environment', () => {
  for (const env of [["environment: 'release-signing'"], ['environment: "release-signing"'], ['environment: release-signing # gate'],
    ['environment:', '  name: release-signing'], ['environment:', "  name: 'release-signing'", '  url: https://x.invalid'],
    ['environment: { name: release-signing, url: https://x.invalid }']]) {
    assert.deepEqual(problems(workflow(job('a', [...env, ...secretStep('APPLE_ID')]))), [], env.join(' / '));
  }
});

test('the environment of one job does not cover the next job, whatever the indentation', () => {
  const text = workflow(job('signed', ['environment: release-signing', ...secretStep('APPLE_ID')]),
    job('plain', secretStep('SPARKLE_ED_PRIVATE_KEY')));
  assert.deepEqual(problems(text), [{ job: 'plain', secret: 'SPARKLE_ED_PRIVATE_KEY', problem: 'secret-without-environment' }]);
  const four = 'name: t\non: push\njobs:\n    signed:\n        environment: release-signing\n        runs-on: x\n' +
    '        steps:\n          - run: echo ${{ secrets.APPLE_ID }}\n    "plain":\n        runs-on: x\n' +
    '        steps:\n          - run: echo ${{ secrets.KEYCHAIN_PASSWORD }}\n';
  assert.deepEqual(problems(four), [{ job: 'plain', secret: 'KEYCHAIN_PASSWORD', problem: 'secret-without-environment' }]);
});

test('a more-indented line that looks like a key (run block, step key) stays in its job', () => {
  const text = workflow(job('a', ['runs-on: x', 'steps:', '  - run: |', '      cat <<X', '      deploy:', '      X',
    '      echo ${{ secrets.APPLE_ID }}']), job('b', ['environment: release-signing', ...secretStep('KEYCHAIN_PASSWORD')]));
  assert.deepEqual(problems(text), [{ job: 'a', secret: 'APPLE_ID', problem: 'secret-without-environment' }]);
  assert.deepEqual(scanWorkflow(text).jobs.map((j) => j.id), ['a', 'b']);
});

test('a signing secret outside any job (workflow env, on:) fails', () => {
  const text = 'name: t\non: push\nenv:\n  KEY: ${{ secrets.SPARKLE_ED_PRIVATE_KEY }}\njobs:\n' +
    job('a', ['environment: release-signing', ...secretStep('APPLE_ID')]) + 'defaults:\n  run:\n    shell: bash # ${{ secrets.APPLE_ID }}\n';
  assert.deepEqual(problems(text), [
    { job: null, secret: 'SPARKLE_ED_PRIVATE_KEY', problem: 'secret-outside-job' },
    { job: null, secret: 'APPLE_ID', problem: 'secret-outside-job' },
  ]);
  assert.deepEqual(checkWorkflow(text, 'w.yml').map((f) => f.line), [4, 15]);
});

test('a job with the environment but no signing secret fails: secret-free jobs stay out of the gate', () => {
  assert.deepEqual(problems(workflow(job('checks', ['environment: release-signing', 'runs-on: x', 'steps:', '  - run: echo ${{ secrets.GITHUB_TOKEN }}']))),
    [{ job: 'checks', secret: null, problem: 'environment-without-secret' }]);
});

test('one job referencing a secret twice reports it once, at its first line', () => {
  const text = workflow(job('a', [...secretStep('APPLE_ID'), '  - run: echo ${{ secrets.APPLE_ID }}']));
  assert.deepEqual(checkWorkflow(text, 'w.yml').map((f) => [f.secret, f.line]), [['APPLE_ID', 8]]);
});

test('a workflow without jobs, or with nothing in it, has no problems', () => {
  assert.deepEqual(checkWorkflow('', 'e.yml'), []);
  assert.deepEqual(checkWorkflow('name: t\non: push\n', 'e.yml'), []);
});

test('checkWorkflowDir reads every .yml and .yaml file in name order', () => {
  const dir = mkdtempSync(join(tmpdir(), 'signing-env-'));
  try {
    writeFileSync(join(dir, 'b.yaml'), workflow(job('b', secretStep('APPLE_ID'))));
    writeFileSync(join(dir, 'a.yml'), workflow(job('a', secretStep('KEYCHAIN_PASSWORD'))));
    writeFileSync(join(dir, 'c.yml'), workflow(job('c', ['environment: release-signing', ...secretStep('APPLE_ID')])));
    writeFileSync(join(dir, 'notes.txt'), '${{ secrets.APPLE_ID }}');
    const result = checkWorkflowDir(dir);
    assert.deepEqual(result.files, ['a.yml', 'b.yaml', 'c.yml']);
    assert.deepEqual(result.problems.map((f) => [f.file, f.job, f.secret]), [['a.yml', 'a', 'KEYCHAIN_PASSWORD'], ['b.yaml', 'b', 'APPLE_ID']]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('the CLI exits 1 and names file, line, job and secret on the failing fixture; 0 on the passing one', () => {
  const bad = spawnSync(process.execPath, [script, '--dir', join(fixtures, 'bad')], { encoding: 'utf8' });
  assert.equal(bad.status, 1, bad.stderr);
  assert.match(bad.stderr, /secret-without-environment\.yml:13: job sign references secrets\.APPLE_ID without environment: release-signing/);
  const good = spawnSync(process.execPath, [script, '--dir', join(fixtures, 'good')], { encoding: 'utf8' });
  assert.equal(good.status, 0, good.stderr);
  assert.match(good.stdout, /^signing-environment: ok \(1 workflow\)$/m);
  const missing = spawnSync(process.execPath, [script, '--dir', join(fixtures, 'absent')], { encoding: 'utf8' });
  assert.equal(missing.status, 2);
  const usage = spawnSync(process.execPath, [script, '--bogus'], { encoding: 'utf8' });
  assert.equal(usage.status, 2);
});

// WI-2: the repository's own workflows.
const workflows = join(here, '../../.github/workflows');

test("the repository's workflows pass: the release job declares release-signing, secret-free jobs do not", () => {
  const result = checkWorkflowDir(workflows);
  assert.ok(result.files.includes('release.yml') && result.files.includes('ci.yml'), result.files.join(', '));
  assert.deepEqual(result.problems, []);
  const release = scanWorkflow(read(join(workflows, 'release.yml'))).jobs;
  assert.deepEqual(release.map(({ id, environment, secrets }) => ({ id, environment, secrets: [...secrets].sort() })),
    [{ id: 'release', environment: 'release-signing', secrets: [...SIGNING_SECRETS].sort() }]);
  const ci = scanWorkflow(read(join(workflows, 'ci.yml'))).jobs;
  assert.ok(ci.some((j) => j.id === 'release-build'), 'the PR-time Release build job (#861) is in ci.yml');
  for (const j of ci) assert.deepEqual([j.environment, j.secrets], [null, []], j.id);
  const cli = spawnSync(process.execPath, [script], { cwd: join(here, '../..'), encoding: 'utf8' });
  assert.equal(cli.status, 0, cli.stderr);
});

// WI-4: the setup wizard stores and lists the signing secrets in the environment, never at repository level, so a
// rotation through it cannot recreate a repository-level copy.
test('the apple-developer-setup wizard reads and writes the signing secrets only in the release-signing environment', () => {
  const wizard = read(join(here, '../../.agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh'));
  assert.match(wizard, /^SECRET_ENV="release-signing"$/m);
  const calls = wizard.split('\n').filter((line) => /\bgh secret (set|list|delete|remove)\b/.test(line));
  assert.ok(calls.length >= 4, calls.join('\n'));
  for (const line of calls) assert.match(line, /\bgh secret (set|list|delete|remove)\b[^|;]*--env "?\$SECRET_ENV"?/, line);
  // Variables (DEVELOPMENT_TEAM) are not secret and stay at repository level, where release.yml's `vars.` reads them.
  assert.match(wizard, /gh variable set "\$name" --body "\$value"/);
});

// WI-3: the runbook and the setup skill say where the secrets live, how the environment is configured, how a rotation
// works with it, and what the owner does to move the six values.
test('the release runbook documents the release-signing environment, rotation and the owner move checklist', () => {
  const readme = read(join(here, '../../docs/release/README.md'));
  const start = readme.indexOf('\n## Signing secrets\n');
  assert.ok(start >= 0, 'docs/release/README.md has a "## Signing secrets" section');
  const section = readme.slice(start, readme.indexOf('\n## ', start + 1));
  for (const name of SIGNING_SECRETS) assert.match(section, new RegExp(`\`${name}\``), name);
  assert.match(section, /`release-signing` environment[^\n]*not (?:as )?repository secrets/);
  assert.match(section, /required reviewer/i);
  assert.match(section, /`main`[^\n]*`mado-v\*`/);
  assert.match(section, /### Rotation\n/);
  assert.match(section, /gh secret set <NAME> --env release-signing/);
  assert.match(section, /### Moving the six secrets \(owner checklist\)\n/);
  assert.match(section, /do not (?:generate|create) a new/i);
  assert.match(section, /gh secret delete/);
  assert.match(section, /gh secret list --env release-signing/);
  assert.match(section, /pending_deployments/);
  assert.doesNotMatch(readme, /Secrets are not protected by a GitHub environment approval gate/);
  assert.doesNotMatch(readme, /That puts these into GitHub Secrets/);
});

test('the apple-developer-setup skill says the secrets live in the release-signing environment', () => {
  const skill = read(join(here, '../../.agents/skills/apple-developer-setup/SKILL.md'));
  assert.match(skill, /`release-signing` environment/);
  assert.match(skill, /gh secret list --env release-signing/);
  assert.match(skill, /docs\/release\/README\.md#signing-secrets/);
  assert.doesNotMatch(skill, /Secrets go only into GitHub Secrets\./);
  assert.doesNotMatch(skill, /gh secret list -R [\w/]+\n/);
});

// Fix round 1 (audit i910-r1, gpt F1 / opus M1, L3): the line scanner must not fail open.
test('fix1: an anchored env carried into a job without the environment fails (gpt F1 two-job case)', () => {
  const text = 'name: t\non: push\njobs:\n  sign:\n    runs-on: macos-26\n    environment: release-signing\n' +
    '    env: &signing_vars\n      APPLE_ID: ${{ secrets.APPLE_ID }}\n    steps:\n      - run: echo sign\n' +
    '  plain:\n    runs-on: ubuntu-latest\n    env: *signing_vars\n    steps:\n      - run: echo plain\n';
  const found = checkWorkflow(text, 'w.yml');
  assert.deepEqual(found.map(({ line, job, problem }) => ({ line, job, problem })), [
    { line: 7, job: 'sign', problem: 'yaml-anchor' },
    { line: 13, job: 'plain', problem: 'yaml-anchor' },
  ]);
});

test('fix1: anchors, aliases and merge keys in YAML structure fail, wherever they sit', () => {
  for (const [lines, expected] of [
    [['runs-on: x', 'steps:', '  - &step', '    run: echo'], 7],
    [['runs-on: x', 'steps:', '  - *step'], 7],
    [['runs-on: x', 'env:', '  <<: *base', 'steps:', '  - run: echo'], 7],
    [['runs-on: x', 'env: { A: *v }', 'steps:', '  - run: echo'], 6],
    [['runs-on: x', 'strategy:', '  matrix:', '    os: [*a, b]', 'steps:', '  - run: echo'], 8],
  ]) {
    const found = checkWorkflow(workflow(job('a', lines)), 'w.yml');
    assert.deepEqual(found.map(({ line, problem }) => [line, problem]), [[expected, 'yaml-anchor']], lines.join(' / '));
  }
  // At workflow level, outside any job.
  const top = checkWorkflow('name: t\non: push\nenv: &e\n  A: b\njobs:\n' + job('a', ['runs-on: x', 'env: *e', 'steps:', '  - run: echo']), 'w.yml');
  assert.deepEqual(top.map(({ line, job, problem }) => [line, job, problem]), [[3, null, 'yaml-anchor'], [8, 'a', 'yaml-anchor']]);
});

test('fix1: & and * inside quotes, expressions, block scalars and plain text are not anchors', () => {
  const lines = ['runs-on: x', "name: 'a &b *c'", 'if: ${{ a && b || c }}', 'env:', '  GLOB: "**/*.swift"',
    "  CRON: '*/5 * * * *'", 'steps:', '  - run: |', '      ls *foo 2>&1 &', '      echo &bar', '      cmd && *other',
    '    env:', '      X: y', '  - run: echo a & b && c', '  - name: x # *comment &comment'];
  assert.deepEqual(checkWorkflow(workflow(job('a', lines)), 'w.yml'), []);
  // The step key after a block scalar is structure again: an alias there still fails.
  const after = checkWorkflow(workflow(job('a', ['runs-on: x', 'steps:', '  - run: |', '      echo', '    env: *e'])), 'w.yml');
  assert.deepEqual(after.map(({ line, problem }) => [line, problem]), [[9, 'yaml-anchor']]);
});

test('fix1: an expression left open on its line fails (multi-line toJSON(secrets) shape)', () => {
  const text = workflow(job('a', ['runs-on: x', 'steps:', '  - run: |', '      echo "${{ toJSON(', '        secrets) }}"']));
  assert.deepEqual(checkWorkflow(text, 'w.yml').map(({ line, job, problem }) => [line, job, problem]), [[8, 'a', 'unterminated-expression']]);
  const plain = workflow(job('a', ['runs-on: x', 'env:', '  A: ${{ secrets', '    .APPLE_ID }}', 'steps:', '  - run: echo']));
  assert.deepEqual(checkWorkflow(plain, 'w.yml').map(({ line, problem }) => [line, problem]), [[7, 'unterminated-expression']]);
  assert.deepEqual(checkWorkflow(workflow(job('a', ['runs-on: x', 'steps:', '  - run: echo ${{ a }} ${{ b }}'])), 'w.yml'), []);
  assert.deepEqual(checkWorkflow(workflow(job('a', ['runs-on: x', 'steps:', '  - run: echo ${{ a }} ${{ b'])), 'w.yml')
    .map((f) => f.problem), ['unterminated-expression']);
});

test('fix1: the CLI names the new problems', () => {
  const dir = mkdtempSync(join(tmpdir(), 'signing-env-'));
  try {
    writeFileSync(join(dir, 'a.yml'), workflow(job('plain', ['runs-on: x', 'env: *x', 'steps:', '  - run: echo ${{ toJSON(', '      secrets) }}'])));
    const run = spawnSync(process.execPath, [script, '--dir', dir], { encoding: 'utf8' });
    assert.equal(run.status, 1);
    assert.match(run.stderr, /a\.yml:6: job plain uses a YAML anchor or alias; signing-secret placement cannot be checked through one/);
    assert.match(run.stderr, /a\.yml:8: job plain has a \$\{\{ expression that does not close on its line/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('fix1 (L3): a CRLF workflow is read like an LF one', () => {
  const lf = workflow(job('a', ['environment: release-signing', ...secretStep('APPLE_ID')]), job('b', secretStep('KEYCHAIN_PASSWORD')));
  const crlf = lf.replace(/\n/g, '\r\n');
  assert.deepEqual(problems(crlf), [{ job: 'b', secret: 'KEYCHAIN_PASSWORD', problem: 'secret-without-environment' }]);
  assert.deepEqual(scanWorkflow(crlf).jobs.map((j) => j.environment), ['release-signing', null]);
});

test('fix1: release.yml and ci.yml have no anchor, alias or open expression and still pass', () => {
  for (const name of ['release.yml', 'ci.yml', 'pages.yml', 'pr-body.yml', 'pr-body-gates.yml']) {
    assert.deepEqual(checkWorkflow(read(join(workflows, name)), name), [], name);
  }
});

// Fix round 2 (opus confirm i910-confirm1, CONFIRM F1/M1 repros a, b, c, d, i): more YAML encodings fail closed.
test('fix2 (repro a): a comment ending in ": |" does not start block-scalar text, so the two-job alias still fails', () => {
  const text = 'name: t\non: push\njobs:\n  sign:\n    runs-on: macos-26\n    environment: release-signing\n' +
    '    steps: # sign: |\n      - env: &signenv\n          APPLE_ID: ${{ secrets.APPLE_ID }}\n        run: echo sign\n' +
    '  other:\n    runs-on: ubuntu-latest\n    steps: # build: |\n      - env: *signenv\n        run: echo other\n';
  assert.deepEqual(checkWorkflow(text, 'w.yml').map(({ line, job, problem }) => [line, job, problem]),
    [[8, 'sign', 'yaml-anchor'], [14, 'other', 'yaml-anchor']]);
  // A quoted value ending in ": |" is not a header either.
  const quoted = workflow(job('a', ['runs-on: x', 'name: "x: |"', 'env: *e', 'steps:', '  - run: echo']));
  assert.deepEqual(checkWorkflow(quoted, 'w.yml').map(({ line, problem }) => [line, problem]), [[7, 'yaml-anchor']]);
});

test('fix2 (repros b, i, c): a double-quoted scalar with a backslash escape, or open at the end of its line, fails', () => {
  for (const [lines, expected] of [
    [['runs-on: x', 'env:', '  A: "${{ secrets.APPLE_\\x49D }}"', 'steps:', '  - run: echo'], [7]],
    [['runs-on: x', 'env:', '  A: "$\\x7B{ toJSON(secrets) }}"', 'steps:', '  - run: echo'], [7]],
    [['runs-on: x', 'env:', '  A: "$\\', '    {{ toJSON(secrets) }}"', 'steps:', '  - run: echo'], [7]],
    [['runs-on: x', 'steps:', '  - run: "echo \\u0024{{ secrets.KEYCHAIN_PASSWORD }}"'], [7]],
    [['runs-on: x', 'env: { A: "\\x41" }', 'steps:', '  - run: echo'], [6]],
  ]) {
    const found = checkWorkflow(workflow(job('a', lines)), 'w.yml').filter((f) => f.problem === 'quoted-escape');
    assert.deepEqual(found.map((f) => f.line), expected, lines.join(' / '));
  }
});

test('fix2: backslashes in block-scalar text, plain scalars and single quotes are not YAML escapes', () => {
  const lines = ['runs-on: x', "name: 'a\\b'", 'env:', '  GLOB: "**/*.swift"', 'steps:', '  - run: |',
    '      echo "a\\nb" | sed "s/\\./x/"', '  - run: printf "%s\\n" x', '  - name: "plain quoted"'];
  assert.deepEqual(checkWorkflow(workflow(job('a', lines)), 'w.yml'), []);
});

test('fix2 (repro d): a YAML tag before an anchor does not hide it', () => {
  for (const lines of [['runs-on: x', 'env: !!map &signenv', '  A: b', 'steps:', '  - run: echo'],
    ['runs-on: x', 'steps:', '  - !!map &step', '    run: echo']]) {
    const found = checkWorkflow(workflow(job('a', lines)), 'w.yml');
    assert.deepEqual(found.map((f) => f.problem), ['yaml-anchor'], lines.join(' / '));
  }
});

test('fix2: the CLI names the quoted-escape problem', () => {
  const dir = mkdtempSync(join(tmpdir(), 'signing-env-'));
  try {
    writeFileSync(join(dir, 'a.yml'), workflow(job('plain', ['runs-on: x', 'env:', '  A: "$\\x7B{ toJSON(secrets) }}"', 'steps:', '  - run: echo'])));
    const run = spawnSync(process.execPath, [script, '--dir', dir], { encoding: 'utf8' });
    assert.equal(run.status, 1);
    assert.match(run.stderr, /a\.yml:7: job plain has a double-quoted string with a backslash escape or open at the end of its line/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('fix1 (opus M3, gpt F2): the owner checklist configures the environment before merge and names the migration mode', () => {
  const readme = read(join(here, '../../docs/release/README.md'));
  const start = readme.indexOf('### Moving the six secrets');
  assert.ok(start >= 0, 'the owner checklist exists');
  const checklist = readme.slice(start, readme.indexOf('\n## ', start));
  const step1 = checklist.slice(checklist.indexOf('\n1. '), checklist.indexOf('\n2. '));
  assert.match(step1, /[Bb]efore merging #910/);
  assert.match(step1, /before any release run/);
  assert.match(step1, /auto-created/);
  assert.match(step1, /configure it/);
  assert.match(checklist, /setup-secrets-wizard\.sh --migrate/);
  assert.doesNotMatch(readme, /so every run, rehearsal or tag, waits for the owner's approval/);
  assert.match(readme, /[Oo]nce the environment is configured/);
});
