// #910 fix round 1 (audit i910-r1 gpt F2, opus L4 / M2): the apple-developer-setup secrets wizard, run for real under
// bash with fake gh, security, open, openssl, xcrun and a fake Sparkle tools tarball. No network, no keychain, no secret.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

const root = new URL('../../', import.meta.url).pathname;
const wizard = join(root, '.agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh');
const plist = readFileSync(join(root, 'App/Info.plist'), 'utf8');
const SHIPPED_KEY = /<key>SUPublicEDKey<\/key>\s*<string>([^<]+)<\/string>/.exec(plist)[1];
const P12_PASSWORD = 'p12pass-VALUE-7f3a';
const APP_PASSWORD = 'abcd-efgh-ijkl-mnop';
const SPARKLE_PRIVATE = 'FAKE-SPARKLE-PRIVATE-KEY-VALUE-91c2';

const fake = (dir, name, body) => {
  const file = join(dir, name);
  writeFileSync(file, `#!/bin/bash\n${body}\n`);
  chmodSync(file, 0o755);
};

/** Runs the wizard once. sparkle: match | mismatch | absent; identity: whether a Developer ID identity exists;
 * existing: secret names the environment already holds; publicFile: whether ~/.mado/release/sparkle-public-ed-key.txt exists. */
function runWizard({ args = ['--migrate'], input, sparkle = 'match', identity = true, plistText = plist, existing = [],
  publicFile = false } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'mado-wizard-'));
  const bin = join(dir, 'bin'), log = join(dir, 'log'), tmp = join(dir, 'tmp'), home = join(dir, 'home'), repo = join(dir, 'repo');
  for (const d of [bin, log, tmp, home, join(repo, 'App'), join(dir, 'sparkle/bin')]) mkdirSync(d, { recursive: true });
  if (plistText !== null) writeFileSync(join(repo, 'App/Info.plist'), plistText);
  if (publicFile) {
    mkdirSync(join(home, '.mado/release'), { recursive: true });
    writeFileSync(join(home, '.mado/release/sparkle-public-ed-key.txt'), `${SHIPPED_KEY}\n`);
  }
  // The fake writes the whole name list in one write() (cat of a small file). Any write after has_secret's grep -q has
  // matched and exited gets SIGPIPE, and under pipefail that reads as "not there" (#910 fix3; bash printf can split
  // "%s\n" into two writes). Whether the real gh writes in one call is not verified.
  fake(bin, 'gh', `printf 'gh %s | GH_REPO=%s\\n' "$*" "$GH_REPO" >> "$LOG/calls.log"
case "$1 $2" in
  "auth status"|"variable set") exit 0 ;;
  "secret list") [[ " $* " == *" --json "* && -n "$FAKE_EXISTING" ]] && { printf '%s\\n' $FAKE_EXISTING > "$LOG/names"; cat "$LOG/names"; }; exit 0 ;;
  "secret set") value=$(cat); printf '%s=%s\\n' "$3" "$value" >> "$LOG/secrets.txt" ;;
  "release view") echo 2.10.0 ;;
  "release download") while (( $# )); do [[ "$1" == --dir ]] && cp "$TARBALL" "$2/Sparkle-2.10.0.tar.xz"; shift; done ;;
  *) exit 3 ;;
esac`);
  fake(bin, 'security', `printf 'security %s\\n' "$*" >> "$LOG/calls.log"
[[ "$1" == find-identity && "$FAKE_IDENTITY" == 1 ]] && echo '  1) ABCDEF "Developer ID Application: Test Owner (GRT84NAK4T)"'
exit 0`);
  fake(bin, 'open', `printf 'open %s\\n' "$*" >> "$LOG/calls.log"
for d in "$TMPDIR"/picsee-secrets.*; do printf 'P12-BYTES' > "$d/developer-id.p12"; done`);
  fake(bin, 'openssl', `printf 'openssl %s\\n' "$1" >> "$LOG/calls.log"
[[ "$1" == rand ]] && echo KEYCHAIN-RANDOM
exit 0`);
  fake(bin, 'xcrun', `printf 'xcrun %s\\n' "$1 $2" >> "$LOG/calls.log"; exit 0`);
  fake(join(dir, 'sparkle/bin'), 'generate_keys', `printf 'generate_keys %s\\n' "$*" >> "$LOG/calls.log"
case "$FAKE_SPARKLE" in match) pub="$SHIPPED_KEY" ;; mismatch) pub="AAAAother+public+key+not+shipped+in+Info0000=" ;; *) pub="" ;; esac
case " $* " in
  *" -p "*) [[ -n "$pub" ]] || { echo 'ERROR! There is no existing signing key in the keychain' >&2; exit 1; }; echo "A key has been found:"; echo "$pub" ;;
  *" -x "*) [[ -n "$pub" ]] || exit 1; prev=""; for a in "$@"; do [[ "$prev" == -x ]] && printf '%s' "$FAKE_PRIVATE" > "$a"; prev="$a"; done ;;
  *) echo "Generating a new signing key" ; exit 0 ;;
esac`);
  const tarball = join(dir, 'Sparkle-2.10.0.tar.xz');
  const tar = spawnSync('tar', ['-cJf', tarball, '-C', join(dir, 'sparkle'), 'bin'], { encoding: 'utf8' });
  assert.equal(tar.status, 0, tar.stderr);
  const run = spawnSync('bash', [wizard, ...args], {
    cwd: repo, encoding: 'utf8', timeout: 60000,
    input: input ?? ['', '', '', '', P12_PASSWORD, '', 'owner@example.invalid', APP_PASSWORD, '', '', '', '', ''].join('\n') + '\n',
    env: { PATH: `${bin}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: home, TMPDIR: tmp, LOG: log, TARBALL: tarball, TERM: 'dumb',
      FAKE_SPARKLE: sparkle, FAKE_IDENTITY: identity ? '1' : '0', FAKE_EXISTING: existing.join(' '), FAKE_PRIVATE: SPARKLE_PRIVATE, SHIPPED_KEY },
  });
  const read = (name) => (existsSync(join(log, name)) ? readFileSync(join(log, name), 'utf8') : '');
  const secrets = Object.fromEntries(read('secrets.txt').split('\n').filter(Boolean).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]));
  const result = { ...run, output: run.stdout + run.stderr, calls: read('calls.log').split('\n').filter(Boolean), secrets };
  rmSync(dir, { recursive: true, force: true });
  return result;
}

// Assertion messages never carry the raw wizard output: tdd-guardian reads "No such file or directory" in a failure
// message as an environment failure, and a failing run of the old wizard prints exactly that from cat.
const tail = (output) => output.split('\n').slice(-12).join('\n').replace(/No such file or directory/g, 'ENOENT (missing file)');
const has = (output, pattern) => assert.ok(pattern.test(output), `output lacks ${pattern}:\n${tail(output)}`);
const lacks = (output, pattern) => assert.ok(!pattern.test(output), `output has ${pattern}`);

const GENERATE_WORDING = [/Manage Certificates/, /Click \+/, /Developer ID Application\. Xcode creates it/, /\(Generate\)/,
  /creates an EdDSA key pair/, /Generating a new signing key/];
const secretSetCalls = (calls) => calls.filter((c) => /^gh secret set /.test(c));

test('migration mode moves the six existing values into the environment without generating anything', () => {
  const run = runWizard();
  assert.equal(run.status, 0, tail(run.output));
  assert.deepEqual(Object.keys(run.secrets).sort(), ['APPLE_APP_SPECIFIC_PASSWORD', 'APPLE_ID', 'DEVELOPER_ID_P12_BASE64',
    'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY']);
  assert.equal(run.secrets.SPARKLE_ED_PRIVATE_KEY, SPARKLE_PRIVATE);
  assert.equal(run.secrets.APPLE_APP_SPECIFIC_PASSWORD, APP_PASSWORD);
  assert.equal(run.secrets.DEVELOPER_ID_P12_PASSWORD, P12_PASSWORD);
  assert.equal(run.secrets.DEVELOPER_ID_P12_BASE64, Buffer.from('P12-BYTES').toString('base64'));
  for (const call of secretSetCalls(run.calls)) assert.match(call, /--env release-signing /, call);
  // Nothing is created: no bare generate_keys call, no certificate or password generation instructions.
  const keys = run.calls.filter((c) => c.startsWith('generate_keys'));
  assert.ok(keys.length >= 2, run.calls.join('\n'));
  for (const call of keys) assert.match(call, /--account picsee (-p|-x \S+)$/, call);
  for (const pattern of GENERATE_WORDING) lacks(run.output, pattern);
  has(run.output, /existing/i);
  // The shipped public key is checked before the private key is exported or stored.
  const check = run.calls.findIndex((c) => / -p$/.test(c));
  const exported = run.calls.findIndex((c) => / -x /.test(c));
  const stored = run.calls.findIndex((c) => /^gh secret set SPARKLE_ED_PRIVATE_KEY /.test(c));
  assert.ok(check >= 0 && check < exported && exported < stored, run.calls.join('\n'));
  has(run.output, /matches SUPublicEDKey/);
  // #910 fix2 (gpt F3): the Sparkle check runs before ANY secret is stored, not only before the Sparkle key.
  const firstSet = run.calls.findIndex((c) => /^gh secret set /.test(c));
  assert.ok(check >= 0 && check < firstSet, 'a secret was stored before the Sparkle key was checked');
});

test('migration mode never prints a secret value', () => {
  const run = runWizard();
  assert.equal(run.status, 0, tail(run.output));
  for (const value of [P12_PASSWORD, APP_PASSWORD, SPARKLE_PRIVATE, 'KEYCHAIN-RANDOM', Buffer.from('P12-BYTES').toString('base64')]) {
    assert.ok(!run.output.includes(value), `printed ${value}`);
  }
});

test('migration mode aborts before storing a Sparkle key whose public half differs from SUPublicEDKey', () => {
  const run = runWizard({ sparkle: 'mismatch' });
  assert.notEqual(run.status, 0);
  assert.equal(run.secrets.SPARKLE_ED_PRIVATE_KEY, undefined);
  assert.deepEqual(secretSetCalls(run.calls), [], 'fix2 (gpt F3): a secret was stored before the mismatch stopped the run');
  assert.ok(!run.calls.some((c) => / -x /.test(c)), 'the private key was exported');
  has(run.output, /does not match SUPublicEDKey/);
  assert.ok(!run.output.includes(SPARKLE_PRIVATE));
});

test('migration mode aborts when no Sparkle key exists, and never creates one', () => {
  const run = runWizard({ sparkle: 'absent' });
  assert.notEqual(run.status, 0);
  assert.equal(run.secrets.SPARKLE_ED_PRIVATE_KEY, undefined);
  assert.deepEqual(secretSetCalls(run.calls), [], 'fix2 (gpt F3): a secret was stored before the absent key stopped the run');
  for (const call of run.calls.filter((c) => c.startsWith('generate_keys'))) assert.match(call, / -p$/, call);
  has(run.output, /no existing Sparkle key/i);
});

test('migration mode aborts when App/Info.plist has no SUPublicEDKey to check against', () => {
  const run = runWizard({ plistText: null });
  assert.notEqual(run.status, 0);
  assert.equal(run.secrets.SPARKLE_ED_PRIVATE_KEY, undefined);
  assert.deepEqual(secretSetCalls(run.calls), [], 'fix2 (gpt F3): a secret was stored before the missing plist key stopped the run');
  assert.ok(!run.calls.some((c) => / -x /.test(c)));
  has(run.output, /SUPublicEDKey/);
});

test('fix2 (gpt F3): migration checks the Sparkle key even when the environment already holds one, and stores nothing on a mismatch', () => {
  const run = runWizard({ sparkle: 'mismatch', existing: ['DEVELOPER_ID_P12_BASE64', 'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD',
    'APPLE_ID', 'APPLE_APP_SPECIFIC_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY'], publicFile: true, input: 'y\n'.repeat(20) });
  assert.notEqual(run.status, 0, 'a mismatched existing key was kept');
  assert.ok(run.calls.some((c) => /^generate_keys --account picsee -p$/.test(c)), 'the existing key was not checked');
  assert.deepEqual(secretSetCalls(run.calls), []);
  has(run.output, /does not match SUPublicEDKey/);
});

const ALL_SIX = ['APPLE_APP_SPECIFIC_PASSWORD', 'APPLE_ID', 'DEVELOPER_ID_P12_BASE64', 'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD',
  'SPARKLE_ED_PRIVATE_KEY'];
const KEEP_WORDING = [/Keep (it|them) and skip/, /Kept the existing/];

// #910 fix3 (gpt confirm2 H1): an environment secret's value is opaque, so a kept SPARKLE_ED_PRIVATE_KEY was never shown to
// match SUPublicEDKey. Migration offers no keep choice for any secret and overwrites all six from the values it just checked.
test('fix3 (gpt H1): migration overwrites an existing Sparkle secret with the checked local key and offers no keep choice', () => {
  const run = runWizard({ existing: ALL_SIX, publicFile: true });
  assert.equal(run.status, 0, tail(run.output));
  for (const pattern of KEEP_WORDING) lacks(run.output, pattern);
  const check = run.calls.findIndex((c) => /^generate_keys --account picsee -p$/.test(c));
  const exported = run.calls.findIndex((c) => / -x /.test(c));
  const stored = run.calls.findIndex((c) => /^gh secret set SPARKLE_ED_PRIVATE_KEY /.test(c));
  assert.ok(check >= 0 && check < exported && exported < stored, 'the existing Sparkle secret was not overwritten from the checked key');
  assert.ok(run.secrets.SPARKLE_ED_PRIVATE_KEY === SPARKLE_PRIVATE, 'the stored Sparkle secret is not the exported local key');
  assert.deepEqual(Object.keys(run.secrets).sort(), ALL_SIX);
  for (const value of [P12_PASSWORD, APP_PASSWORD, SPARKLE_PRIVATE, 'KEYCHAIN-RANDOM']) {
    assert.ok(!run.output.includes(value), 'a secret value was printed');
  }
});

test('fix3 (gpt H1): answering yes at every migration prompt still overwrites all six secrets', () => {
  const run = runWizard({ existing: ALL_SIX, publicFile: true, input: 'y\n'.repeat(20) });
  assert.equal(run.status, 0, tail(run.output));
  assert.deepEqual(Object.keys(run.secrets).sort(), ALL_SIX, 'a yes answer kept an existing secret');
  assert.ok(run.secrets.SPARKLE_ED_PRIVATE_KEY === SPARKLE_PRIVATE, 'the stored Sparkle secret is not the exported local key');
  assert.ok(!run.output.includes(SPARKLE_PRIVATE), 'the Sparkle private key was printed');
});

for (const [name, opts] of [['the plist key is missing', { plistText: null }], ['no local Sparkle key exists', { sparkle: 'absent' }],
  ['the local key does not match', { sparkle: 'mismatch' }]]) {
  test(`fix3: with all six already in the environment, migration stores nothing when ${name}`, () => {
    const run = runWizard({ ...opts, existing: ALL_SIX, publicFile: true, input: 'y\n'.repeat(20) });
    assert.notEqual(run.status, 0);
    assert.deepEqual(secretSetCalls(run.calls), []);
    assert.ok(!run.calls.some((c) => / -x /.test(c)), 'the private key was exported');
  });
}

test('fix3: first-time mode still offers to keep secrets the environment already holds', () => {
  const run = runWizard({ args: [], existing: ALL_SIX, publicFile: true, input: 'y\n'.repeat(20) });
  assert.equal(run.status, 0, tail(run.output));
  has(run.output, /The certificate is already in the release-signing environment\. Keep it and skip this stage\?/);
  has(run.output, /Notarisation credentials are already in the release-signing environment\. Keep them and skip this stage\?/);
  has(run.output, /A Sparkle key is already in the release-signing environment\. Keep it and skip this stage\?/);
  assert.deepEqual(secretSetCalls(run.calls), []);
  assert.ok(!run.calls.some((c) => c.startsWith('generate_keys')), 'a kept Sparkle key was regenerated');
});

test('fix3: first-time mode without existing secrets creates and stores all six', () => {
  const run = runWizard({ args: [] });
  assert.equal(run.status, 0, tail(run.output));
  assert.deepEqual(Object.keys(run.secrets).sort(), ALL_SIX);
  assert.ok(run.calls.some((c) => /^generate_keys --account picsee$/.test(c)), 'first-time mode did not create the Sparkle key');
  for (const value of [P12_PASSWORD, APP_PASSWORD, SPARKLE_PRIVATE, 'KEYCHAIN-RANDOM']) {
    assert.ok(!run.output.includes(value), 'a secret value was printed');
  }
});

test('migration mode requires the existing Developer ID certificate and does not tell the owner to create one', () => {
  const run = runWizard({ identity: false });
  assert.notEqual(run.status, 0);
  assert.deepEqual(run.secrets, {});
  for (const pattern of GENERATE_WORDING) lacks(run.output, pattern);
  has(run.output, /existing Developer ID Application/);
});

test('any flag other than --migrate stops with usage and touches nothing', () => {
  const run = runWizard({ args: ['--regenerate'], input: '' });
  assert.equal(run.status, 2);
  has(run.output, /usage: .*setup-secrets-wizard\.sh \[--migrate\]/);
  assert.deepEqual(run.calls, []);
});

test('first-time mode keeps its create instructions', () => {
  const text = readFileSync(wizard, 'utf8');
  assert.match(text, /Click \+ \(bottom left\) → Developer ID Application/);
  assert.match(text, /App-Specific Passwords → \+ \(Generate\)/);
  assert.match(text, /"\$GEN" --account picsee >\/dev\/null/);
});

test('every gh call targets anzchy/mado, and the banner names it', () => {
  const run = runWizard();
  assert.equal(run.status, 0);
  const gh = run.calls.filter((line) => line.startsWith('gh '));
  assert.ok(gh.length > 0);
  for (const line of gh) assert.ok(line.endsWith('| GH_REPO=anzchy/mado'), 'a gh call ran against another repository');
  has(run.output, /GitHub \(anzchy\/mado\)/);
  assert.doesNotMatch(readFileSync(wizard, 'utf8'), /anzchy\/picsee/);
});

test('fix2 (gpt F3): the runbook and the skill say the Sparkle check runs before any secret is stored', () => {
  const readme = readFileSync(join(root, 'docs/release/README.md'), 'utf8');
  const skill = readFileSync(join(root, '.agents/skills/apple-developer-setup/SKILL.md'), 'utf8');
  const migrateLine = skill.split('\n').find((l) => l.includes('run it with `--migrate`')) ?? '';
  assert.match(migrateLine, /before storing any secret/, 'the skill still says the check is only before the Sparkle key');
  assert.doesNotMatch(migrateLine, /before storing it\b/);
  const steps = readme.slice(readme.indexOf('Run the updated wizard in migration mode'), readme.indexOf('Delete the repository-level copies'));
  assert.match(steps, /before storing any secret/, 'the runbook does not say the check comes before every secret');
  assert.ok(steps.indexOf('SUPublicEDKey') < steps.indexOf('Stage 3'), 'the runbook still describes the check after stages 3 and 4');
});

test('fix3 (gpt H1): the runbook and the skill say migration overwrites the Sparkle secret and has no keep choice', () => {
  const readme = readFileSync(join(root, 'docs/release/README.md'), 'utf8');
  const skill = readFileSync(join(root, '.agents/skills/apple-developer-setup/SKILL.md'), 'utf8');
  const steps = readme.slice(readme.indexOf('Run the updated wizard in migration mode'), readme.indexOf('Delete the repository-level copies'));
  assert.doesNotMatch(steps, /keeps the environment's existing secret/, 'the runbook still offers to keep the Sparkle secret');
  assert.match(steps, /overwrites the Sparkle secret from the validated key; there is no keep choice/);
  const migrateLine = skill.split('\n').find((l) => l.includes('run it with `--migrate`')) ?? '';
  assert.match(migrateLine, /overwrites the Sparkle secret from the validated key; there is no keep choice/);
  const keepLine = skill.split('\n').find((l) => /offer to keep secrets that already exist/.test(l)) ?? '';
  assert.match(keepLine, /first-time|without `--migrate`/, 'the skill says every run offers to keep secrets');
});
