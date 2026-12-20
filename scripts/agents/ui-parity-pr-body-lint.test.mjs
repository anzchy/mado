import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync, rmSync, unlinkSync, symlinkSync, lstatSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkGates, checkUIParity, checkMadoVerifyEvidence, checkSmokeInputs, checkJourneySync } from './ui-parity-pr-body-lint.mjs';

function assertLinkedGh(bin, fixture) {
  if (process.env.MADO_PARITY_FRESH_GH === '1') return;
  const executable = join(bin, 'gh');
  assert.equal(lstatSync(executable).isSymbolicLink(), true, `${fixture}: fake gh must be linked`);
  assert.equal(realpathSync(executable), fileURLToPath(new URL(`./fixtures/${fixture}`, import.meta.url)));
  assert.match(execFileSync('git', ['ls-files', '-s', '--', `scripts/agents/fixtures/${fixture}`],
    { cwd: fileURLToPath(new URL('../../', import.meta.url)), encoding: 'utf8' }), /^100755 /);
}

test('i1038 fix1 trusted CLI enforces shipped provenance and code commit trailers', t => {
  const repo=mkdtempSync(join(tmpdir(),'pr-kind-cli-'));
  t.after(()=>rmSync(repo,{recursive:true,force:true}));
  const git=(...args)=>execFileSync('git',args,{cwd:repo,encoding:'utf8'}).trim();
  const write=(path,content)=>{mkdirSync(join(repo,path,'..'),{recursive:true});writeFileSync(join(repo,path),content);};
  git('init','-q','-b','topic');git('config','user.email','test@example.invalid');git('config','user.name','Test');
  git('config','core.hooksPath','/dev/null');
  write('docs/feature-ledger.md','| VIEW-01 | viewer | Partial | 单元 | P1-01 | x | verify |\n');
  git('add','.');git('commit','-qm','base');const base=git('rev-parse','HEAD');git('branch','base');
  const script=fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs',import.meta.url));
  const body=join(repo,'.git','body.md');
  const run=(extra='')=>{writeFileSync(body,completeGates(git('rev-parse','HEAD'))+`\nDevice-Smoke: n/a — no UI change\n${extra}`);return spawnSync(process.execPath,[script,'--base','base','--body-file',body],{cwd:repo,encoding:'utf8'});};
  write('docs/feature-ledger.md','| VIEW-01 | viewer | Shipped | 真机 | P1-01 | x | verify |\n');
  write('docs/validation/run.md',`Tested-source-SHA: ${base}\nFix-SHA: ${base}\n`);
  git('add','.');git('commit','-qm','record','-m','Validated-by: tester run=run-1');
  assert.equal(run().status,0,'trusted CLI accepts a merged tested source and record fix');
  write('docs/validation/run.md',`Tested-source-SHA: ${base}\n`);
  git('add','.');git('commit','-qm','remove fix','-m','Validated-by: tester run=run-2');
  assert.match(run(`Fix-SHA: ${base}`).stderr,/docs\/validation\/run.md.*Fix-SHA/);
  git('checkout','-q','-b','code','base');
  write('scripts/tool.mjs','// code\n');git('add','.');git('commit','-qm','code','-m','  Validated-by: tester run=wrong');
  assert.match(run().stderr,/commit.*Validated-by/);
  git('checkout','-q','-b','ledger','base');
  write('docs/feature-ledger.md','| VIEW-01 | viewer \\| crop | Shipped | 真机 | P1-01 | x | verify |\n');
  git('add','.');git('commit','-qm','promote without record');
  assert.match(run().stderr,/docs\/feature-ledger.md row VIEW-01.*Shipped/);
});

test('i1038 fix1 trusted CLI accepts a record rename and rejects delete-only', t => {
  const repo=mkdtempSync(join(tmpdir(),'pr-kind-rename-'));
  t.after(()=>rmSync(repo,{recursive:true,force:true}));
  const git=(...args)=>execFileSync('git',args,{cwd:repo,encoding:'utf8'}).trim();
  const write=(path,content)=>{mkdirSync(join(repo,path,'..'),{recursive:true});writeFileSync(join(repo,path),content);};
  git('init','-q','-b','topic');git('config','user.email','test@example.invalid');git('config','user.name','Test');
  git('config','core.hooksPath','/dev/null');
  write('seed.txt','seed\n');git('add','.');git('commit','-qm','seed');const source=git('rev-parse','HEAD');
  write('docs/validation/old.md',`Tested-source-SHA: ${source}\n`);
  git('add','.');git('commit','-qm','base record');git('branch','base');
  const script=fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs',import.meta.url));
  const body=join(repo,'.git','body.md');
  const run=()=>{writeFileSync(body,completeGates(git('rev-parse','HEAD'))+'\nDevice-Smoke: n/a — no UI change\n');return spawnSync(process.execPath,[script,'--base','base','--body-file',body],{cwd:repo,encoding:'utf8'});};
  git('mv','docs/validation/old.md','docs/validation/new.md');
  git('commit','-qm','rename record','-m','Validated-by: tester run=rename');
  assert.equal(run().status,0,'renamed final record passes trusted CLI');
  git('checkout','-q','-b','deletion','base');
  git('rm','docs/validation/old.md');git('commit','-qm','delete record','-m','Validated-by: tester run=delete');
  assert.match(run().stderr,/docs\/validation.*record present at HEAD/);
});

test('i1038 fix2 trusted CLI rejects cross-boundary renames regardless of rename config', t => {
  const repo=mkdtempSync(join(tmpdir(),'pr-kind-boundary-'));
  t.after(()=>rmSync(repo,{recursive:true,force:true}));
  const git=(...args)=>execFileSync('git',args,{cwd:repo,encoding:'utf8'}).trim();
  const write=(path,content)=>{mkdirSync(join(repo,path,'..'),{recursive:true});writeFileSync(join(repo,path),content);};
  git('init','-q','-b','topic');git('config','user.email','test@example.invalid');git('config','user.name','Test');
  git('config','core.hooksPath','/dev/null');git('config','diff.renames','true');
  write('seed.txt','seed\n');git('add','.');git('commit','-qm','seed');const source=git('rev-parse','HEAD');
  const content=`Tested-source-SHA: ${source}\n`;
  write('docs/ordinary.md',content);write('docs/validation/old.md',content);
  git('add','.');git('commit','-qm','base');git('branch','base');
  const script=fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs',import.meta.url));
  const body=join(repo,'.git','body.md');
  const run=()=>{writeFileSync(body,completeGates(git('rev-parse','HEAD'))+'\nDevice-Smoke: n/a — no UI change\n');return spawnSync(process.execPath,[script,'--base','base','--body-file',body],{cwd:repo,encoding:'utf8'});};
  git('checkout','-q','-b','into-validation','base');
  git('mv','docs/ordinary.md','docs/validation/new.md');
  git('commit','-qm','move into validation','-m','Validated-by: tester run=move-in');
  assert.match(run().stderr,/mixed PR.*docs\/ordinary\.md/);
  git('checkout','-q','-b','out-of-validation','base');
  git('mv','docs/validation/old.md','docs/moved.md');
  git('commit','-qm','move out of validation','-m','Validated-by: tester run=move-out');
  assert.match(run().stderr,/mixed PR.*docs\/moved\.md/);
});

test('i1038 fix2 trusted CLI uses actual final Git trailers', t => {
  const repo=mkdtempSync(join(tmpdir(),'pr-kind-trailers-'));
  t.after(()=>rmSync(repo,{recursive:true,force:true}));
  const git=(...args)=>execFileSync('git',args,{cwd:repo,encoding:'utf8'}).trim();
  const write=(path,content)=>{mkdirSync(join(repo,path,'..'),{recursive:true});writeFileSync(join(repo,path),content);};
  git('init','-q','-b','topic');git('config','user.email','test@example.invalid');git('config','user.name','Test');git('config','core.hooksPath','/dev/null');
  write('seed.txt','seed\n');git('add','.');git('commit','-qm','seed');const source=git('rev-parse','HEAD');git('branch','base');
  const script=fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs',import.meta.url));
  const body=join(repo,'.git','body.md');
  const run=()=>{writeFileSync(body,completeGates(git('rev-parse','HEAD'))+'\nDevice-Smoke: n/a — no UI change\n');return spawnSync(process.execPath,[script,'--base','base','--body-file',body],{cwd:repo,encoding:'utf8'});};
  git('checkout','-q','-b','code-example','base');
  write('scripts/tool.mjs','// code\n');git('add','.');
  git('commit','-qm','explain','-m','Validated-by: tester run=example\n\nThis was an example, not a trailer.');
  assert.equal(run().status,0,'a body example is not a trailer');
  git('checkout','-q','-b','folded-record','base');
  write('docs/validation/run.md',`Tested-source-SHA: ${source}\n`);git('add','.');
  git('commit','-qm','record','-m','Validated-by: tester\n run=run-1');
  assert.equal(run().status,0,'folded trailer is accepted');
  git('checkout','-q','-b','broken-fold','base');
  write('docs/validation/run.md',`Tested-source-SHA: ${source}\n`);git('add','.');
  git('commit','-qm','record','-m','Validated-by: tester run=run-1\n invalid');
  assert.match(run().stderr,/Validated-by/);
});

const journeyPath = 'design/prototypes/picsee-browser/states/journeys.html';
const statePath = 'design/prototypes/picsee-browser/states/capture-bar.html';
const stringsPath = 'App/Resources/Localizable.xcstrings';
const catalog = {states: [{file: 'capture-bar.html'}]};
const journeyHtml = "{ id: 'J5', name: 'Capture' }";
const updated = 'Journey-Sync: updated J5, states/capture-bar.html — explained the changed capture path';
const na = 'Journey-Sync: n/a (internal-refactor) — This only rearranges private helpers.';
const journey = (body, files, diff = '', before = {}, after = {}) =>
  checkJourneySync(body, files, diff, before, after, catalog, journeyHtml);
const appDiff = (path, line) => `diff --git a/${path} b/${path}\n+++ b/${path}\n@@ -0,0 +1 @@\n${line}\n`;

test('i1016 triggers on xcstrings, view and chrome files, or added App UI tokens', () => {
  assert.equal(journey('', [stringsPath], '', {}, {}).ok, false);
  for (const file of ['App/Viewer/ViewerView.swift', 'Packages/MadoKit/Sources/MadoMacUI/WindowController.swift',
    'App/Commands/CommandMenuBuilder.swift', 'App/UI/MainToolbarItem.swift', 'App/UI/MainWindowFrame.swift']) {
    assert.equal(journey('', [file]).ok, false, file);
  }
  for (const token of ['Button(', 'Menu(', 'NSMenuItem', 'Text(', '.help(', '.accessibilityLabel(', 'CommandGroup', '.frame(width:']) {
    assert.equal(journey('', ['App/Logic/Helper.swift'], appDiff('App/Logic/Helper.swift', `+${token}`)).ok, false, token);
  }
});

test('i1016 ignores non-view refactors, removed UI tokens and untriggered bodies', () => {
  assert.deepEqual(journey('', ['App/Logic/Helper.swift'], appDiff('App/Logic/Helper.swift', '+private let count = 1')), {ok: true});
  assert.deepEqual(journey('', ['App/Logic/Helper.swift'], appDiff('App/Logic/Helper.swift', '-Button(')), {ok: true});
  assert.deepEqual(journey('', ['scripts/agents/tool.mjs']), {ok: true});
  assert.deepEqual(journey(updated, ['scripts/agents/tool.mjs']), {ok: true});
});

test('i1016 accepts updated IDs and typed n/a', () => {
  assert.deepEqual(journey(updated, ['App/UI/CaptureView.swift', statePath]), {ok: true});
  assert.deepEqual(journey('Journey-Sync: updated J5 - changed capture flow', ['App/UI/CaptureView.swift', journeyPath]), {ok: true});
  assert.deepEqual(journey(na, ['App/UI/CaptureView.swift']), {ok: true});
});

test('i1016 rejects missing, duplicate and malformed Journey-Sync declarations', () => {
  const files = ['App/UI/CaptureView.swift', statePath];
  for (const body of ['', `${updated}\n${na}`, 'Journey-Sync: updated J99 — changed flow',
    'Journey-Sync: updated states/missing.html — changed flow',
    'Journey-Sync: n/a (internal-refactor) — too short',
    'Journey-Sync: n/a (made-up) — This is a long enough explanation.']) {
    const result = journey(body, files);
    assert.equal(result.ok, false, body);
    assert.match(result.reason, /App\/UI\/CaptureView\.swift/);
    assert.match(result.reason, /Journey-Sync: updated/);
    assert.match(result.reason, /Journey-Sync: n\/a/);
  }
  assert.equal(journey(updated, ['App/UI/CaptureView.swift']).ok, false);
});

test('i1016 n/a refuses changed user-facing xcstrings keys but allows shouldTranslate false', () => {
  const old = {strings: {'Menu Save': {localizations: {en: {stringUnit: {value: 'Save'}}}}}};
  const changed = {strings: {'Menu Save': {localizations: {en: {stringUnit: {value: 'Save Copy'}}}}}};
  const result = journey(na, [stringsPath], '', old, changed);
  assert.equal(result.ok, false);
  assert.match(result.reason, /Menu Save/);
  assert.deepEqual(journey(na, [stringsPath], '', {}, {strings: {'Debug Key': {shouldTranslate: false}}}), {ok: true});
});

test('i1016 fix1 long malformed updated line returns within a bounded child run', () => {
  const source = `import {checkJourneySync} from ${JSON.stringify(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url).href)};
const result = checkJourneySync('Journey-Sync: updated' + ' '.repeat(8200) + 'x', ['App/UI/CaptureView.swift'], '', {}, {}, {states:[]}, '');
if (result.ok) process.exitCode = 1;`;
  const run = spawnSync(process.execPath, ['--input-type=module', '-e', source], {encoding: 'utf8', timeout: 1500});
  assert.equal(run.status, 0, `long line exceeded 1.5s or passed: ${run.error?.message ?? run.stderr}`);
});

test('i1016 fix1 rejects whitespace-only updated explanations for all separators', () => {
  for (const dash of ['—', '–', '-']) {
    const result = journey(`Journey-Sync: updated J5 ${dash}   `, ['App/UI/CaptureView.swift', journeyPath]);
    assert.equal(result.ok, false, dash);
  }
});

test('i1016 fix1 ignores Journey-Sync lines in fenced code blocks', () => {
  assert.deepEqual(journey('```md\nJourney-Sync: n/a (internal-refactor) — This is quoted guidance, not a declaration.\n```\n' + na,
    ['App/UI/CaptureView.swift']), {ok:true});
  assert.equal(journey('```md\n' + na + '\n```', ['App/UI/CaptureView.swift']).ok, false);
});

test('i1016 fix1 associates real Git patches with non-ASCII, spaced and quoted paths', t => {
  for (const name of ['é Helper.swift', 'Space Helper.swift', 'Quote"Helper.swift']) {
    const repo = mkdtempSync(join(tmpdir(), 'journey-patch-'));
    t.after(() => rmSync(repo, {recursive:true, force:true}));
    const git = (...args) => execFileSync('git', args, {cwd:repo, encoding:'utf8'}).trim();
    git('init', '-q', '-b', 'main');
    git('config', 'user.email', 'test@example.invalid');
    git('config', 'user.name', 'Test');
    const file = `App/Logic/${name}`;
    mkdirSync(join(repo, 'App/Logic'), {recursive:true});
    writeFileSync(join(repo, file), 'let hidden = 1\n');
    git('add', file); git('commit', '-qm', 'base');
    writeFileSync(join(repo, file), 'let visible = Text("hello")\n');
    git('add', file); git('commit', '-qm', 'UI token');
    const patch = git('diff', '--no-ext-diff', '--no-renames', '-U0', 'HEAD^..HEAD', '--', 'App/');
    const result = journey('', [file], patch);
    assert.equal(result.ok, false, `${name}: ${patch}`);
    assert.match(result.reason, /triggered by:/);
    assert.ok(result.reason.includes(file), result.reason);
  }
});

function journeyCliFixture(t) {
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

test('i1016 fix1 catalog deletion and move accept a valid updated declaration through CLI', t => {
  for (const move of [false, true]) {
    const f = journeyCliFixture(t);
    if (move) {
      f.write('App/Resources/Archived.xcstrings', readFileSync(join(f.repo, stringsPath)));
      f.git('add', 'App/Resources/Archived.xcstrings');
    }
    unlinkSync(join(f.repo, stringsPath));
    f.write(journeyPath, journeyHtml + '\n<!-- reviewed -->');
    f.git('add', '-u', stringsPath, journeyPath);
    f.git('commit', '-qm', move ? 'move catalog' : 'delete catalog');
    const result = f.run('Journey-Sync: updated J5 — described the removed catalog');
    assert.equal(result.status, 0, move ? 'catalog move must pass' : 'catalog deletion must pass');
  }
});

test('i1016 fix1 malformed committed catalog reports Journey-Sync diagnostics', t => {
  const f = journeyCliFixture(t);
  f.write(stringsPath, '{'); f.git('add', stringsPath); f.git('commit', '-qm', 'broken catalog');
  const result = f.run('');
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /Journey-Sync:.*malformed.*App\/Resources\/Localizable\.xcstrings/s);
  assert.match(result.stderr, /Journey-Sync: updated/);
  assert.match(result.stderr, /Journey-Sync: n\/a/);
});

test('i1016 fix1 CLI reads committed catalog and design IDs despite dirty working tree', t => {
  const f = journeyCliFixture(t);
  f.write(stringsPath, JSON.stringify({strings:{Save:{localizations:{en:{stringUnit:{value:'Save Copy'}}}}}}));
  f.git('add', stringsPath); f.git('commit', '-qm', 'changed wording');
  f.write(stringsPath, JSON.stringify({strings:{Save:{localizations:{en:{stringUnit:{value:'Save'}}}}}}));
  const rejected = f.run(na);
  assert.equal(rejected.status, 1, rejected.stderr);
  assert.match(rejected.stderr, /user-facing keys: Save/);

  const g = journeyCliFixture(t);
  g.write('App/UI/CaptureView.swift', 'struct CaptureView {}\n');
  g.write(journeyPath, journeyHtml + '\n<!-- reviewed -->');
  g.git('add', 'App/UI/CaptureView.swift', journeyPath); g.git('commit', '-qm', 'changed UI and journey');
  g.write(journeyPath, 'no journey IDs');
  g.write('design/prototypes/picsee-browser/states/manifest.json', JSON.stringify({states:[]}));
  const accepted = g.run(updated);
  assert.equal(accepted.status, 0, accepted.stderr);
});

test('i1016 fix1 CLI discovers App changes when launched from a subdirectory', t => {
  const f = journeyCliFixture(t);
  f.write('App/UI/CaptureView.swift', 'struct CaptureView {}\n');
  f.git('add', 'App/UI/CaptureView.swift'); f.git('commit', '-qm', 'changed UI');
  const result = f.run('', join(f.repo, 'App'));
  assert.equal(result.status, 1, result.stderr);
  assert.match(result.stderr, /Journey-Sync:.*App\/UI\/CaptureView\.swift/s);
});

const uiFiles = ['App/UI/InspectorPlaceholder.swift', 'App/Commands/CommandMenu.swift', 'Packages/MadoKit/Sources/MadoMacUI/States/ViewerStateHost.swift'];
const table = '## UI-Parity\n\n| State | Design | Assertion | Status |\n|---|---|---|---|\n| Empty | abc | test | AUTO-PASS |\n';
const head = '3de39c6012345678901234567890123456789012';
const oldHead = 'a'.repeat(40);
const codeSame = 'b'.repeat(40);
const evidenceLink = id => `https://github.com/anzchy/mado/issues/766#issuecomment-${id}`;
const evidenceMarker = sha => `<!-- mado-verify issue=766 task=i766h2 head=${sha} -->`;
const evidenceCheck = (body, files, comments, expected = head) =>
  checkMadoVerifyEvidence(body, files, expected, url => {
    const value = comments[url];
    if (value instanceof Error) throw value;
    return value;
  });

test('i766h2 matching mado-verify issue comment covers the PR head', () => {
  const link = evidenceLink(123);
  assert.deepEqual(evidenceCheck(`Evidence: ${link}`, uiFiles, {[link]: evidenceMarker(head)}), {ok:true});
});

test('i766h2 stale mado-verify comment fails', () => {
  const link = evidenceLink(123);
  assert.match(evidenceCheck(link, uiFiles, {[link]: evidenceMarker(oldHead)}).reason, /head.*match|stale/i);
});

test('i766h2 missing or non-comment link fails', () => {
  assert.match(evidenceCheck('', uiFiles, {}).reason, /issue comment link/i);
  assert.match(evidenceCheck('https://github.com/anzchy/mado/issues/766', uiFiles, {}).reason, /issue comment link/i);
});

test('i766h2 tooling-only diff needs no evidence link', () => {
  assert.deepEqual(evidenceCheck('', ['scripts/agents/ui-parity-pr-body-lint.mjs'], {}), {ok:true});
});

test('i766h2 failed comment lookup fails closed', () => {
  const link = evidenceLink(123);
  assert.match(evidenceCheck(link, uiFiles, {[link]: new Error('rate limited')}).reason, /lookup failed, retry/i);
});

test('i766h2 one matching link among several passes', () => {
  const stale = evidenceLink(123), fresh = evidenceLink(124);
  assert.deepEqual(evidenceCheck(`${stale}\n${fresh}`, uiFiles,
    {[stale]: evidenceMarker(oldHead), [fresh]: evidenceMarker(head)}), {ok:true});
});

test('i766h2 linked comment without the mado-verify head marker fails', () => {
  const link = evidenceLink(125);
  assert.match(evidenceCheck(link, uiFiles, {[link]:'Verified tests on this branch.'}).reason,
    /head marker/i);
});

test('i766h2 PR-body workflow gives the trusted lint a read-only issue token', () => {
  const gatesURL=new URL('../../.github/workflows/pr-body-gates.yml', import.meta.url);
  const workflow=existsSync(gatesURL)?readFileSync(gatesURL,'utf8'):'';
  const job=workflow.split('  pr-body-gates:')[1];
  assert.match(job,/permissions:\n\s+contents: read\n\s+issues: read/);
  assert.match(job,/GH_TOKEN: \$\{\{ github\.token \}\}/);
});

test('PR body Gates fetches and binds the current PR before trusted lint', () => {
  const gatesURL=new URL('../../.github/workflows/pr-body-gates.yml',import.meta.url);
  const workflow=existsSync(gatesURL)?readFileSync(gatesURL,'utf8'):'';
  assert.match(workflow,/name: PR body Gates/);
  assert.match(workflow,/types: \[opened, edited, synchronize, reopened\]/);
  assert.match(workflow,/pull-requests: read/);
  assert.match(workflow,/GET.*pulls|gh api.*pulls/);
  assert.match(workflow,/github\.event\.pull_request\.head\.sha/);
  assert.match(workflow,/github\.event\.pull_request\.base\.sha/);
  assert.match(workflow,/github\.event\.pull_request\.head\.ref/);
  assert.match(workflow,/github\.event\.pull_request\.base\.ref/);
  assert.doesNotMatch(workflow,/PR_BODY: \$\{\{ github\.event\.pull_request\.body \}\}/);
  assert.match(workflow,/node \.\.\/trusted\/scripts\/agents\/ui-parity-pr-body-lint\.mjs/);
});

test('Agent tooling uses trusted decision, unchanged test steps and an explicit required summary', () => {
  const workflow=readFileSync(new URL('../../.github/workflows/pr-body.yml',import.meta.url),'utf8');
  assert.match(workflow,/run-name: tooling:/);
  assert.match(workflow,/tooling-decision:\n    name: Agent tooling decision/);
  assert.match(workflow,/actions: read/);
  assert.match(workflow,/pull-requests: read/);
  assert.match(workflow,/trusted\/scripts\/agents\/agent-tooling-reuse\.mjs/);
  assert.match(workflow,/agent-tests:\n    name: Agent tooling tests\n    needs: tooling-decision/);
  assert.match(workflow,/agent-tooling:\n    name: Agent tooling\n    needs: \[tooling-decision, agent-tests\]\n    if: always\(\)/);
  assert.match(workflow,/run: node --test scripts\/agents\/\*\.test\.mjs scripts\/perf\/\*\.test\.mjs scripts\/ledger\/\*\.test\.mjs scripts\/tdd\/\*\.test\.mjs scripts\/hooks\/\*\.test\.mjs/);
  assert.match(workflow,/cancel-in-progress: false/);
});

test('PR body lint uses the checked out current target commit as its diff base', () => {
  const workflow=readFileSync(new URL('../../.github/workflows/pr-body-gates.yml',import.meta.url),'utf8');
  assert.match(workflow,/git cat-file -e "\$EXPECTED_BASE\^\{commit\}"/);
  assert.match(workflow,/git fetch origin "\$EXPECTED_BASE"/);
  assert.match(workflow,/--base "\$EXPECTED_BASE" --body-file/);
  assert.doesNotMatch(workflow,/--base origin\/main/);
});

test('PR body CI shell validates latest identity and resolves the exact target SHA from its working directory', t => {
  const root=mkdtempSync(join(tmpdir(),'pr-body-current-ci-'));
  t.after(()=>rmSync(root,{recursive:true,force:true}));
  const prHead=join(root,'pr-head'), origin=join(root,'origin'), bin=join(root,'bin');
  mkdirSync(prHead);mkdirSync(origin);mkdirSync(bin);
  const git=(cwd,...args)=>execFileSync('git',args,{cwd,encoding:'utf8'}).trim();
  git(prHead,'init','-q','-b','topic');git(prHead,'config','user.email','test@example.invalid');
  git(prHead,'config','user.name','Test');writeFileSync(join(prHead,'README.md'),'head\n');
  git(prHead,'add','README.md');git(prHead,'commit','-qm','head');const head=git(prHead,'rev-parse','HEAD');
  git(origin,'init','-q','-b','release');git(origin,'config','user.email','test@example.invalid');
  git(origin,'config','user.name','Test');writeFileSync(join(origin,'README.md'),'base\n');
  git(origin,'add','README.md');git(origin,'commit','-qm','base');const base=git(origin,'rev-parse','HEAD');
  git(prHead,'remote','add','origin',origin);
  const trusted=join(root,'trusted','scripts','agents');mkdirSync(trusted,{recursive:true});
  writeFileSync(join(trusted,'ui-parity-pr-body-lint.mjs'),
    "export function checkGates() {}\nimport {readFileSync,writeFileSync} from 'node:fs';\nimport {execFileSync} from 'node:child_process';\nconst a=process.argv;execFileSync('git',['cat-file','-e',a[a.indexOf('--base')+1]+'^{commit}']);writeFileSync(process.env.LINT_CALLED,readFileSync(a[a.indexOf('--body-file')+1],'utf8'));\n");
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin,'gh'),'#!/bin/sh\nprintf "%s" "$MOCK_PR"\n',{mode:0o755});
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-shell.sh', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-shell.sh');
  const workflow=readFileSync(new URL('../../.github/workflows/pr-body-gates.yml',import.meta.url),'utf8');
  const step=workflow.split('      - name: Check PR body gates\n')[1];
  const shell=step.match(/        run: \|\n((?:          .*\n)+)/)?.[1]
    .split('\n').filter(Boolean).map(line=>line.slice(10)).join('\n');
  assert.ok(shell,'missing body gate shell');
  const called=join(root,'lint-called');
  const payload=(sha=head,target=base)=>JSON.stringify({number:7,state:'open',body:'latest body',
    head:{sha,ref:'topic'},base:{sha:target,ref:'release'}});
  const env={...process.env,PATH:`${bin}:${process.env.PATH}`,RUNNER_TEMP:root,GITHUB_REPOSITORY:'anzchy/mado',
    EXPECTED_PR:'7',EXPECTED_HEAD:head,EXPECTED_BASE:base,EXPECTED_HEAD_REF:'topic',EXPECTED_BASE_REF:'release',
    MOCK_PR:payload(),LINT_CALLED:called};
  const run=extra=>spawnSync('bash',['-eu','-c',shell],{cwd:prHead,env:{...env,...extra},encoding:'utf8'});
  const fetched=run();assert.equal(fetched.status,0,fetched.stdout+fetched.stderr);
  assert.equal(readFileSync(called,'utf8'),'latest body');
  git(prHead,'remote','set-url','origin',join(root,'missing-origin'));
  unlinkSync(called);
  const local=run();assert.equal(local.status,0,local.stdout+local.stderr);
  assert.equal(readFileSync(called,'utf8'),'latest body');
  unlinkSync(called);
  const stale=run({MOCK_PR:payload('c'.repeat(40))});
  assert.equal(stale.status,1,stale.stdout+stale.stderr);assert.equal(existsSync(called),false);
  const missing=run({EXPECTED_BASE:'d'.repeat(40),MOCK_PR:payload(head,'d'.repeat(40))});
  assert.notEqual(missing.status,0,missing.stdout+missing.stderr);assert.equal(existsSync(called),false);
});

test('i766h2 CLI fetches the comment for --expect and fails closed on lookup errors', t => {
  const repo = mkdtempSync(join(tmpdir(), 'mado-verify-pr-lint-'));
  t.after(() => rmSync(repo, {recursive:true, force:true}));
  const git = (...args) => execFileSync('git', args, {cwd:repo, encoding:'utf8'}).trim();
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  writeFileSync(join(repo, 'README.md'), 'base\n');
  git('add', 'README.md');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  mkdirSync(join(repo, 'App'));
  writeFileSync(join(repo, 'App/Canvas.swift'), 'struct Canvas {}\n');
  git('add', 'App/Canvas.swift');
  git('commit', '-qm', 'App change');
  const currentHead=git('rev-parse', 'HEAD');
  const bin=join(repo,'bin');
  mkdirSync(bin);
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin,'gh'), `#!${process.execPath}\nrequire('node:fs').writeFileSync(process.env.GH_CALLED,'yes');if(process.env.GH_FAIL==='1')process.exit(1);console.log(JSON.stringify({body:process.env.GH_BODY}));\n`, {mode:0o755});
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-tracked.cjs', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-tracked.cjs');
  const link=evidenceLink(321);
  const body=join(repo,'body.md');
  writeFileSync(body, `${table}\nDevice-Smoke: n/a — test fixture\n${completeGates(currentHead)}\n${link}\n`);
  const called=join(repo,'gh-called');
  const script=fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const run=(extra={})=>spawnSync(process.execPath,[script,'--base','base','--body-file',body,'--expect',currentHead],
    {cwd:repo,encoding:'utf8',env:{...process.env,PATH:`${bin}:${process.env.PATH}`,GH_CALLED:called,GH_BODY:evidenceMarker(currentHead),...extra}});
  const good=run();
  assert.equal(good.status,0,good.stdout+good.stderr);
  assert.equal(existsSync(called),true,'CLI must fetch the linked comment');
  const failed=run({GH_FAIL:'1'});
  assert.equal(failed.status,1,failed.stdout+failed.stderr);
  assert.match(failed.stderr,/lookup failed, retry/i);
  const stale=spawnSync(process.execPath,[script,'--base','base','--body-file',body,'--expect',oldHead],
    {cwd:repo,encoding:'utf8',env:{...process.env,PATH:`${bin}:${process.env.PATH}`,GH_CALLED:called,GH_BODY:evidenceMarker(currentHead)}});
  assert.equal(stale.status,1,stale.stdout+stale.stderr);
  assert.match(stale.stderr,/--expect does not match current PR head/);
});
const gatesTable = rows => `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${rows.join('\n')}\n`;
const completeGates = (currentHead = head) => {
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

test('i1038 keeps Gates, Journey-Sync, Device-Smoke and UI-Parity checks independent', () => {
  assert.deepEqual(checkGates(completeGates(head), head), {ok:true});
  assert.deepEqual(journey('', ['scripts/agents/pr-kind-lint.mjs']), {ok:true});
  assert.deepEqual(checkSmokeInputs('', ['scripts/agents/pr-kind-lint.mjs']), {ok:true});
  assert.deepEqual(checkUIParity('', ['scripts/agents/pr-kind-lint.mjs']), {ok:true});
  assert.equal(checkGates(completeGates(head).replace('| ledger | PASS |', '| ledger | FAIL |'), head).ok,false);
  assert.equal(journey('', ['App/UI/CaptureView.swift']).ok,false);
  assert.equal(checkUIParity('', uiFiles).ok,false);
  assert.equal(checkSmokeInputs('Device-Smoke: PASS ' + head + ' run=1 — smoke', ['App/MadoApp.swift']).ok,false);
});

test('PR template Gates rows satisfy checkGates and follow the emitted lane order', () => {
  const template = readFileSync(new URL('../../.agents/skills/pr/SKILL.md', import.meta.url), 'utf8');
  const gates = template.match(/## Gates\n([\s\S]*?)\nDevice-Smoke:/)?.[1];
  assert.ok(gates, 'missing template Gates table');
  const body = `## Gates\n${gates}`.replaceAll('<head-sha>', head);
  assert.deepEqual(checkGates(body, head), { ok: true });
  const lanes = text => [...text.matchAll(/^\| ([a-z-]+) \|/gm)].map(match => match[1]);
  assert.deepEqual(lanes(body), lanes(completeGates()));
});

test('UI parity contract lists every fixed Gates lane', () => {
  const contract = readFileSync(new URL('../../docs/agents/ui-parity-contract.md', import.meta.url), 'utf8');
  const fixed = contract.match(/固定 lanes 为 (.*?)，各出现一次/)?.[1];
  assert.ok(fixed, 'missing fixed lane list');
  const lanes = [...completeGates().matchAll(/^\| ([a-z-]+) \|/gm)].map(match => match[1]);
  assert.deepEqual([...fixed.matchAll(/`([^`]+)`/g)].map(match => match[1]), lanes);
});

function assertGatesRejectedByAPIAndCLI(t, fixture, reason) {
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

function assertGatesAcceptedByAPIAndCLI(t, fixture) {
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

test('Gates rejects a second Gates section through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `\n## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /duplicate ## Gates section/);
});

test('Gates rejects a Gates rerun heading through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `\n## Gates rerun\n\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /ambiguous Gates heading: ## Gates rerun/);
});

test('Gates rejects a level-three Gates heading through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `\n### Gates\n\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /ambiguous Gates heading: ### Gates/);
});

test('Gates rejects a lowercase gates heading through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead).replace('## Gates', '## gates'),
    /ambiguous Gates heading: ## gates/);
});

test('Gates rejects a setext Gates section after Summary through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `\n## Summary\n\nGates\n---\n\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /ambiguous Gates heading: Gates/);
});

test('Gates rejects an equals-underlined setext Gates section through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `\n## Summary\n\nGates\n===\n\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /ambiguous Gates heading: Gates/);
});

test('Gates accepts an ordinary setext section after the table through API and CLI', t => {
  assertGatesAcceptedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + '\nSummary\n---\n\nTooling-only change.\n');
});

test('Gates does not mistake its table separator for a setext underline through API and CLI', t => {
  assertGatesAcceptedByAPIAndCLI(t, currentHead => completeGates(currentHead));
});

test('Gates rejects a prose-separated FAIL row through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    + `Rerun results:\n\n| package-tests | FAIL | ${currentHead} | failed rerun |\n`,
  /unconsumed Gates row/);
});

test('Gates rejects a complete table only inside a fence through API and CLI', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => `\`\`\`markdown\n${completeGates(currentHead)}\`\`\`\n`, /missing ## Gates table/);
});

test('Gates rejects lowercase code same as stale-head evidence', () => {
  const stale = completeGates().replace(`| package-tests | PASS | ${head.slice(0, 8)} |`, `| package-tests | PASS | ${oldHead} |`);
  const result = checkGates(stale.replace('owner-gates swift=0', `owner-gates swift=0; code same ${codeSame}`), head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /stale head/);
});

test('Gates accepts a complete table', () => {
  assert.equal(checkGates(completeGates(), head).ok, true);
});

test('Gates rejects a missing table', () => {
  const result = checkGates('## Summary\n\nNo gate evidence.\n', head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /missing ## Gates table/);
});

test('Gates rejects a missing app-tests lane', () => {
  const body = completeGates().split('\n').filter(line => !line.startsWith('| app-tests |')).join('\n');
  const result = checkGates(body, head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /missing app-tests/);
});

test('Gates requires design-check even in a legacy body', t => {
  assertGatesRejectedByAPIAndCLI(t, currentHead => completeGates(currentHead)
    .split('\n').filter(line => !line.startsWith('| design-check |')).join('\n'),
  /missing design-check lane/);
});

test('Gates rejects a duplicate lane', () => {
  const result = checkGates(completeGates() + '| ledger | N/A | — | duplicate |\n', head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /duplicate ledger/);
});

test('Gates rejects an invalid status', () => {
  const result = checkGates(completeGates().replace('| package-tests | PASS |', '| package-tests | UNKNOWN |'), head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /invalid status/);
});

test('Gates rejects PASS without a SHA', () => {
  const result = checkGates(completeGates().replace(`| package-tests | PASS | ${head.slice(0, 8)} |`, '| package-tests | PASS | — |'), head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /package-tests.*SHA/);
});

test('Gates rejects N/A without a reason', () => {
  const result = checkGates(completeGates().replace('| audit | N/A | — | tooling-only change |', '| audit | N/A | — | — |'), head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /audit.*reason/);
});

test('Gates rejects stale-head PASS without CODE same and accepts exact rebase evidence', () => {
  const stale = completeGates().replace(`| package-tests | PASS | ${head.slice(0, 8)} |`, `| package-tests | PASS | ${oldHead} |`);
  const rejected = checkGates(stale, head);
  assert.equal(rejected.ok, false);
  assert.match(rejected.reason, /stale head/);
  assert.equal(checkGates(stale.replace('owner-gates swift=0', `owner-gates swift=0; CODE same ${codeSame}`), head).ok, true);
});

test('Gates rejects any FAIL row', () => {
  const result = checkGates(completeGates().replace('| node-tooling | PASS |', '| node-tooling | FAIL |'), head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /FAIL row/);
});

test('Gates accepts app-tests NOT RUN with a reason', () => {
  const body = completeGates().replace(`| app-tests | PASS | ${head.slice(0, 8)} | CI App tests |`, '| app-tests | NOT RUN | — | manual CI run with app_tests=false |');
  assert.equal(checkGates(body, head).ok, true);
});

test('Gates rejects Device-Smoke PASS when its row is N/A', () => {
  const body = completeGates() + `\nDevice-Smoke: PASS ${head.slice(0, 8)} run=device — changed path\n`;
  const result = checkGates(body, head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /Device-Smoke/);
});

test('Gates rejects a Device-Smoke SHA mismatch', () => {
  const body = completeGates()
    .replace('| device-smoke | N/A | — | no user-visible change |', `| device-smoke | PASS | ${head.slice(0, 8)} | device run |`)
    + `\nDevice-Smoke: PASS ${head.slice(0, 7)} run=device — changed path\n`;
  const result = checkGates(body, head);
  assert.equal(result.ok, false);
  assert.match(result.reason, /Device-Smoke.*SHA/);
});

test('Gates rejects PR 307 historical prose and accepts its fail-closed transcription', () => {
  const original = readFileSync(new URL('./fixtures/pr-307-body.md', import.meta.url), 'utf8');
  const historicalHead = '7ac5e013e7946afc4a563893e08223066375b4f1';
  const missing = checkGates(original, historicalHead);
  assert.equal(missing.ok, false);
  assert.match(missing.reason, /ambiguous Gates heading: ## Gates \(delegator,/);
  const transcribed = gatesTable([
    '| package-tests | NOT VERIFIED | 639588e7 | original reports 1319 tests on an older head; no CODE same evidence |',
    '| package-coverage | NOT VERIFIED | 639588e7 | original reports 14550/14550 lines on an older head; no CODE same evidence |',
    '| app-tests | NOT VERIFIED | 639588e7 | original reports 167 tests on an older head; no CODE same evidence |',
    '| unsigned-build | NOT VERIFIED | 639588e7 | original reports CI unsigned build on an older head; no CODE same evidence |',
    '| node-tooling | NOT VERIFIED | 639588e7 | original reports Node tests on an older head; no CODE same evidence |',
    '| ledger | NOT VERIFIED | 639588e7 | original reports ledger check on an older head; no CODE same evidence |',
    '| diff-check | NOT VERIFIED | 639588e7 | original reports diff check on an older head; no CODE same evidence |',
    '| design-check | NOT VERIFIED | 639588e7 | historical PR has no design gate evidence |',
    '| audit | NOT VERIFIED | 639588e7 | original audit confirmed an older head; no CODE same evidence |',
    '| device-smoke | NOT VERIFIED | 639588e7 | original smoke passed on an older head; no CODE same evidence |',
  ]);
  assert.equal(checkGates(transcribed, historicalHead).ok, true);
});

test('UI changes require a populated UI-Parity table', () => {
  for (const file of uiFiles) {
    assert.equal(checkUIParity('## Summary\n\nDone\n', [file]).ok, false);
    assert.equal(checkUIParity('## UI-Parity\n\nNo changes\n', [file]).ok, false);
    assert.equal(checkUIParity('## UI-Parity\n\n| State | Status |\n|---|---|\n', [file]).ok, false);
    assert.equal(checkUIParity(table, [file]).ok, true);
  }
});

test('non-App changes do not require the table', () => {
  assert.equal(checkUIParity('', ['scripts/device/device.py']).ok, true);
});

test('per-state status accepts only the contract values and rejects FAIL', () => {
  for (const status of ['AUTO-PASS', 'PENDING(P3-10)', 'NOT VERIFIED']) {
    assert.equal(checkUIParity(table.replace('AUTO-PASS', status), uiFiles).ok, true, status);
  }
  for (const status of ['FAIL', 'PASS', 'PENDING', 'UNKNOWN']) {
    assert.equal(checkUIParity(table.replace('AUTO-PASS', status), uiFiles).ok, false, status);
  }
  assert.equal(checkUIParity(table + '| Broken | abc | test | FAIL |\n', uiFiles).ok, false);
});

test('deletion-only UI diff requires a table through the CLI', t => {
  const repo = mkdtempSync(join(tmpdir(), 'picsee-ui-lint-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' });
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, 'App/UI'), { recursive: true });
  const view = join(repo, 'App/UI/OldView.swift');
  writeFileSync(view, 'struct OldView {}\n');
  git('add', 'App/UI/OldView.swift');
  git('commit', '-qm', 'add view');
  git('branch', 'base');
  unlinkSync(view);
  git('add', 'App/UI/OldView.swift');
  git('commit', '-qm', 'delete view');
  const body = join(repo, 'body.md');
  writeFileSync(body, '## Summary\n\nDeleted old view.\n');
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const currentGates = () => completeGates(git('rev-parse', 'HEAD').trim());
  const bin=join(repo,'bin');
  mkdirSync(bin);
  if (process.env.MADO_PARITY_FRESH_GH === '1') {
  writeFileSync(join(bin,'gh'), `#!${process.execPath}\nconsole.log(JSON.stringify({body:process.env.GH_BODY}));\n`,{mode:0o755});
  } else {
    symlinkSync(fileURLToPath(new URL('./fixtures/fake-gh-body.cjs', import.meta.url)), join(bin, 'gh'));
  }
  assertLinkedGh(bin, 'fake-gh-body.cjs');
  const runLint=(base='base')=>{
    const withJourney = join(repo, 'body-journey.md');
    writeFileSync(withJourney, readFileSync(body, 'utf8') + '\n' + na + '\n');
    return spawnSync(process.execPath,[script,'--base',base,'--body-file',withJourney],
      {cwd:repo,encoding:'utf8',env:{...process.env,PATH:`${bin}:${process.env.PATH}`,GH_BODY:evidenceMarker(git('rev-parse','HEAD').trim())}});
  };
  const link=evidenceLink(321);
  const result = runLint();
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /UI-Parity/);
  writeFileSync(body, table);
  const withoutSmoke = runLint();
  assert.equal(withoutSmoke.status, 1, withoutSmoke.stdout + withoutSmoke.stderr);
  assert.match(withoutSmoke.stderr, /Device-Smoke/);
  writeFileSync(body, table + '\n' + currentGates() + '\nDevice-Smoke: n/a — test only\n'+link+'\n');
  const validExemption = runLint();
  assert.equal(validExemption.status, 0, validExemption.stdout + validExemption.stderr);
  for (const smoke of ['Device-Smoke: n/a —   ', 'Device-Smoke: FAIL abc1234 run=offline — broken path',
    'Device-Smoke: PASS abc1234 run=offline — path\nDevice-Smoke: FAIL abc1234 run=offline — broken path',
    'Device-Smoke: PASS abc1234 run=offline — path\nDevice-Smoke: n/a —   ']) {
    writeFileSync(body, table + '\n' + currentGates() + '\n' + smoke + '\n');
    const rejected = runLint();
    assert.equal(rejected.status, 1, smoke + rejected.stdout + rejected.stderr);
  }
  writeFileSync(body, table + '\n' + currentGates() + '\nDevice-Smoke: n/a — no user-visible behavior changed\n'+link+'\n');
  const exempt = runLint();
  assert.equal(exempt.status, 0, exempt.stdout + exempt.stderr);
  const notVerifiedGates = currentGates().replace('| device-smoke | N/A | — | no user-visible change |',
    '| device-smoke | NOT VERIFIED | abc1234 | delegated device run pending |');
  writeFileSync(body, table + '\n' + notVerifiedGates + '\nDevice-Smoke: NOT VERIFIED abc1234 run=offline — delegated device run pending\n'+link+'\n');
  const valid = runLint();
  assert.equal(valid.status, 0, valid.stdout + valid.stderr);
  git('branch', 'after-ui');
  mkdirSync(join(repo, 'scripts'), { recursive: true });
  writeFileSync(join(repo, 'scripts/check.py'), 'print("ok")\n');
  git('add', 'scripts/check.py');
  git('commit', '-qm', 'add non-App script');
  writeFileSync(body, currentGates() + '\nDevice-Smoke: n/a — non-App script only\n');
  const nonApp = runLint('after-ui');
  assert.equal(nonApp.status, 0, nonApp.stdout + nonApp.stderr);
  writeFileSync(body, currentGates() + '\nDevice-Smoke: n/a —   \n');
  const nonAppMissingReason = runLint('after-ui');
  assert.equal(nonAppMissingReason.status, 1, nonAppMissingReason.stdout + nonAppMissingReason.stderr);
});

test('rename out of App still checks the deleted App path', t => {
  const repo = mkdtempSync(join(tmpdir(), 'picsee-ui-rename-'));
  t.after(() => rmSync(repo, { recursive: true, force: true }));
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8' });
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'Test');
  mkdirSync(join(repo, 'App/Commands'), { recursive: true });
  writeFileSync(join(repo, 'App/Commands/Old.swift'), 'struct Old {}\n');
  git('add', 'App/Commands/Old.swift');
  git('commit', '-qm', 'base');
  git('branch', 'base');
  mkdirSync(join(repo, 'scripts'), { recursive: true });
  git('mv', 'App/Commands/Old.swift', 'scripts/Old.swift');
  git('commit', '-qm', 'move');
  const body = join(repo, 'body.md');
  writeFileSync(body, 'No table\n');
  const script = fileURLToPath(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url));
  const result = spawnSync(process.execPath, [script, '--base', 'base', '--body-file', body],
    { cwd: repo, encoding: 'utf8' });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /UI-Parity/);
});

const codeGateLanes = ['package-tests', 'package-macui-tests', 'app-tests', 'unsigned-build', 'walking-skeleton'];
const staleGate = (lane, sha = oldHead, source = 'recorded run', currentHead = head) => {
  const row = `| ${lane} | PASS | ${sha} | ${source} |`;
  const body = completeGates(currentHead);
  return body.includes(`| ${lane} |`)
    ? body.replace(new RegExp(`^\\| ${lane} \\|.*$`, 'm'), row)
    : body + row + '\n';
};
const staleFailure = lane => ({ ok: false, reason: `${lane} PASS has a stale head without CODE same evidence` });
const changedPathsAdapter = changed => ({
  isAncestor: () => true,
  inputsChanged: (_sha, _head, inputs) => inputs.some(input => changed.some(file => input === '.' || file === input || file.startsWith(input))),
});

test('Gates accepts ancestor package evidence after a garden-only commit', () => {
  assert.deepEqual(checkGates(staleGate('package-tests'), head, changedPathsAdapter(['docs/feature-ledger.md'])), { ok: true });
});

test('Gates accepts every code lane after unrelated docs-only commits', () => {
  for (const lane of codeGateLanes) {
    assert.deepEqual(checkGates(staleGate(lane), head, changedPathsAdapter(['docs/notes.md'])), { ok: true }, lane);
  }
});

test('Gates rejects changed code inputs even with CODE same evidence', () => {
  for (const lane of codeGateLanes) {
    for (const source of ['recorded run', `recorded run CODE same ${codeSame}`]) {
      assert.deepEqual(checkGates(staleGate(lane, oldHead, source), head, changedPathsAdapter(['App/Changed.swift'])), source.includes('CODE same')
        ? { ok: false, reason: `${lane} PASS has a stale head: inputs changed since ${oldHead}` }
        : staleFailure(lane));
    }
  }
});

test('Gates checks ledger, design and tooling inputs separately', () => {
  for (const [lane, changed] of [['ledger', 'docs/feature-ledger.md'], ['design-check', 'design/index.html'], ['node-tooling', 'scripts/agents/new.test.mjs']]) {
    assert.deepEqual(checkGates(staleGate(lane), head, changedPathsAdapter([changed])), staleFailure(lane));
    assert.deepEqual(checkGates(staleGate(lane), head, changedPathsAdapter([])), { ok: true });
  }
  // Agent tests read repository documents and references, so their conservative input is the entire tree.
  assert.deepEqual(checkGates(staleGate('node-tooling'), head, changedPathsAdapter(['docs/notes.md'])), staleFailure('node-tooling'));
  assert.deepEqual(checkGates(staleGate('ledger'), head, changedPathsAdapter(['docs/notes.md'])), { ok: true });
});

test('Gates keeps historical CODE same policy for non-ancestor and undeclared lanes', () => {
  const nonAncestor = { isAncestor: () => false, inputsChanged: () => false };
  for (const lane of ['package-tests', 'package-coverage', 'diff-check', 'audit', 'device-smoke', 'gardener', 'unknown-lane']) {
    const adapter = ['package-tests', 'package-coverage'].includes(lane) ? nonAncestor : changedPathsAdapter([]);
    assert.deepEqual(checkGates(staleGate(lane), head, adapter), staleFailure(lane));
    assert.deepEqual(checkGates(staleGate(lane, oldHead, `CODE same ${codeSame}`), head, adapter), { ok: true });
    for (const source of [`code same ${codeSame}`, 'CODE same abc1234']) {
      assert.deepEqual(checkGates(staleGate(lane, oldHead, source), head, adapter), staleFailure(lane));
    }
  }
});

test('Gates fails closed on unknown SHA and git adapter errors', () => {
  for (const adapter of [
    { isAncestor: () => undefined, inputsChanged: () => false },
    { isAncestor: () => { throw Error('git unavailable'); }, inputsChanged: () => false },
    { isAncestor: () => true, inputsChanged: () => undefined },
    { isAncestor: () => true, inputsChanged: () => { throw Error('diff failed'); } },
  ]) {
    assert.deepEqual(checkGates(staleGate('package-tests'), head, adapter), staleFailure('package-tests'));
    assert.deepEqual(checkGates(staleGate('package-tests', oldHead, `CODE same ${codeSame}`), head, adapter), { ok: true });
  }
});

test('Gates supports 7-40 hex ancestor SHAs and stays pure without an adapter', () => {
  for (const sha of [oldHead.slice(0, 7), oldHead.slice(0, 8), oldHead, oldHead.toUpperCase()]) {
    assert.deepEqual(checkGates(staleGate('package-tests', sha), head, changedPathsAdapter([])), { ok: true });
    assert.deepEqual(checkGates(staleGate('package-tests', sha), head), staleFailure('package-tests'));
  }
  for (const sha of ['aaaaaa', 'a'.repeat(41), 'zzzzzzz']) {
    assert.match(checkGates(staleGate('package-tests', sha), head, changedPathsAdapter([])).reason, /needs a 7-40 hex SHA/);
  }
  assert.deepEqual(checkGates(completeGates(), head), { ok: true });
});

function gatesGitFixture(t) {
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
const assertCLIPass = result => {
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /UI-Parity PR body: PASS/);
};
const assertCLIStale = (result, lane) => {
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.ok(result.stderr.includes(`${lane} PASS has a stale head`), result.stderr);
};

test('CLI accepts a garden-only ancestor and resolves short SHA evidence', t => {
  const { base, change, run } = gatesGitFixture(t);
  change('docs/feature-ledger.md');
  for (const sha of [base, base.slice(0, 7), base.slice(0, 8), base.toUpperCase()]) {
    assertCLIPass(run('package-tests', sha));
  }
  assertCLIStale(run('ledger', base), 'ledger');
  assertCLIStale(run('unsigned-build', base), 'unsigned-build');
});

for (const lane of [...codeGateLanes, 'package-coverage']) {
  test(`CLI invalidates ${lane} evidence after only THIRD_PARTY_NOTICES.md changes`, t => {
    const { git, base, change, run } = gatesGitFixture(t);
    assertCLIPass(run(lane, base));
    const sha = change('THIRD_PARTY_NOTICES.md');
    assert.equal(git('diff', '--name-only', base, sha), 'THIRD_PARTY_NOTICES.md');
    assertCLIStale(run(lane, base), lane);
    const marked = run(lane, base, `CODE same ${codeSame}`);
    assertCLIStale(marked, lane);
    assert.ok(marked.stderr.includes(`inputs changed since ${base}`), marked.stderr);
    assertCLIPass(run(lane, sha));
  });
}

test('CLI guards every mandatory input for every declared code lane', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  const mandatoryFiles = ['App/Changed.swift', 'AppTests/Changed.swift', 'Packages/Changed.swift', 'UITests/Changed.swift', 'project.yml'];
  let pairs = 0;
  for (const file of mandatoryFiles) {
    git('checkout', '-q', '--detach', base);
    change(file);
    for (const lane of codeGateLanes) {
      assertCLIStale(run(lane, base), lane);
      assertCLIStale(run(lane, base, `CODE same ${codeSame}`), lane);
      pairs++;
    }
  }
  assert.equal(pairs, codeGateLanes.length * mandatoryFiles.length);
  git('checkout', '-q', '--detach', base);
  change('docs/notes.md');
  for (const lane of codeGateLanes) assertCLIPass(run(lane, base));
});

test('CLI enforces real ledger, design and agent tooling inputs', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  for (const [lane, file] of [['ledger', 'docs/feature-ledger.html'], ['design-check', 'scripts/verify_design_catalog.js'], ['node-tooling', 'scripts/agents/tool.mjs']]) {
    git('checkout', '-q', '--detach', base);
    change(file);
    assertCLIStale(run(lane, base), lane);
    assertCLIStale(run(lane, base, `CODE same ${codeSame}`), lane);
    assertCLIPass(run('package-tests', base));
  }
});

test('CLI requires CODE same for pre-rebase and unknown SHAs', t => {
  const { git, base, change, run } = gatesGitFixture(t);
  const divergent = change('docs/pre-rebase.md');
  git('checkout', '-q', '--detach', base);
  change('docs/rebased.md');
  for (const sha of [divergent, 'f'.repeat(40)]) {
    assertCLIStale(run('package-tests', sha), 'package-tests');
    assertCLIPass(run('package-tests', sha, `CODE same ${codeSame}`));
    assertCLIStale(run('package-tests', sha, `code same ${codeSame}`), 'package-tests');
  }
});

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

const checkerAck = (sha, families = 'ledger,design', rationale = 'Update checker rules', audits = '~/.mado/herdr/gpt-auditor/i471-audit.md,~/.mado/herdr/opus-auditor/i471-confirm.md') =>
  `Checker-Change: ${sha} families=${families} — ${rationale} — audits: ${audits}`;

function checkerGitFixture(t) {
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

// Issue 734: the device smoke verdict follows the App build inputs. `inputs=<hash>` on a PASS line is compared with the
// App-inputs hash of the PR head through the adapter's appInputsHash boundary (stubbed here; the real one in the CLI
// test below).
const inputsHash = 'c'.repeat(64);
const otherHash = 'd'.repeat(64);
const smokeSha = oldHead.slice(0, 8);
const smokeGates = (sha = smokeSha, source = 'device run i734') => completeGates()
  .replace('| device-smoke | N/A | — | no user-visible change |', `| device-smoke | PASS | ${sha} | ${source} |`);
const smokeLine = (sha = smokeSha, inputs = `inputs=${inputsHash}`) =>
  `\nDevice-Smoke: PASS ${sha} run=i734d1 ${inputs} — changed path\n`;
const hashAdapter = (value, calls = []) => ({
  appInputsHash: rev => { calls.push(rev); if (value instanceof Error) throw value; return value; },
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

// Issue 734 fix round 1 (audit F1): inputs= is bound to the smoked commit. The lint hashes the SHA on the Device-Smoke
// line too; the claim must equal that hash and the head's.
const keyedAdapter = hashes => ({
  appInputsHash: rev => {
    if (!Object.hasOwn(hashes, rev)) throw Error(`SHA must uniquely name a commit object: ${rev}`);
    if (hashes[rev] instanceof Error) throw hashes[rev];
    return hashes[rev];
  },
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
