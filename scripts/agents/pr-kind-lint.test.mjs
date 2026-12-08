import test from 'node:test';
import assert from 'node:assert/strict';
import { checkPRKind } from './pr-kind-lint.mjs';

const sha = 'a'.repeat(40), fix = 'b'.repeat(40);
const record = 'docs/validation/P-device.md';
const valid = { paths: [record], commits: [{sha, message:'Validated-by: tester run=run-1'}], ledgerDiff:'', body:'', records:{[record]:`Tested-source-SHA: ${sha}\nFix-SHA: ${fix}`}, base:'c'.repeat(40), containsCommit: () => true };
const code = { ...valid, paths:['scripts/tool.mjs'], commits:[{sha,message:'Implemented-by: agent'}], records:{} };
const row = (sign, status) => `${sign}| VIEW-01 | viewer | ${status} | 单元 | P1-01 | x | verify |`;
const shipped = `${row('-', 'Partial')}\n${row('+', 'Shipped')}`;
const fail = (input, pattern) => { const result=checkPRKind(input); assert.equal(result.ok,false); assert.match(result.reason,pattern); };

test('classifies final paths; empty, mixed and ledger-only', () => {
  assert.equal(checkPRKind(valid).kind,'validation');
  assert.equal(checkPRKind(code).kind,'code');
  assert.equal(checkPRKind({...code,paths:['docs/feature-ledger.md']}).kind,'code');
  assert.equal(checkPRKind({...code,paths:[]}).kind,'code');
  fail({...valid,paths:[]},/Validated-by/);
  fail({...valid,paths:[record,'App/X.swift']},/App\/X.swift/);
  assert.equal(checkPRKind({...valid,paths:[record,'docs/feature-ledger.md']}).kind,'validation');
});
test('code commits and ledger promotions', () => {
  assert.equal(checkPRKind({...code,ledgerDiff:row('+','Shipped')}).ok,false);
  assert.equal(checkPRKind({...code,ledgerDiff:`${row('-','Shipped')}\n${row('+','Shipped')}`}).ok,true);
  fail({...code,commits:[...code.commits,{sha:fix,message:'Validated-by: tester run=1'}]},/bbbbbbbb|Validated-by/);
  fail({...code,paths:['scripts/tool.mjs',record]},/docs\/validation/);
  fail({...code,ledgerDiff:shipped},/VIEW-01/);
  fail({...code,ledgerDiff:`${row('-','Partial')}\n${row('+','Shipped').replace('verify |','verify \\| extra |')}`},/VIEW-01/);
});
test('validation commits and Shipped source provenance', () => {
  assert.equal(checkPRKind(valid).ok,true);
  fail({...valid,commits:[{sha,message:'no trailer'}]},/aaaaaaaa|Validated-by/);
  fail({...valid,commits:[{sha,message:'Validated-by: tester'}]},/aaaaaaaa|run=/);
  fail({...valid,records:{[record]:''}},/docs\/validation\/P-device.md/);
  fail({...valid,records:{[record]:'run details only'}},/Tested-source-SHA/);
  fail({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped,records:{}},/docs\/validation\/P-device.md|source/i);
  fail({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped,containsCommit:(a,b)=>a===sha&&b===valid.base},/bbbbbbbb|fix/i);
  assert.equal(checkPRKind({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped}).ok,true);
  fail({...valid,paths:['docs/feature-ledger.md'],ledgerDiff:shipped},/Validated-by|Shipped/i);
});

// Captured from gh pr view on 2026-12-07; these are final changed paths and commit trailers, not PR-body claims.
const replay = [
  [965,['docs/validation/P-device-20261129-v003.md'],['device-tester run=v003-batch-1129'],'validation'],
  [974,['docs/validation/P-device-20261130-v003-run2.md'],['device-tester run=v003-batch-1130'],'validation'],
  [979,['docs/validation/P-device-20261201-v003-run3-5.md'],['independent-device-tester run=v003-batch-1203'],'validation'],
  [988,['docs/validation/P-device-20261202-v003-2x-macbook.md'],['tester run=v003-2x-1202'],'validation'],
  [1034,['App/CaptureHelper/CaptureBarView.swift','App/CaptureHelper/CaptureHelperMain.swift','AppTests/Issue985CaptureBarTooltipPanelTests.swift','AppTests/Issue985CaptureBarTooltipTests.swift','Packages/MadoKit/Sources/MadoApplication/Capture/CaptureBarTooltip.swift','Packages/MadoKit/Tests/MadoApplicationTests/Issue985CaptureBarTooltipModelTests.swift'],Array(11).fill(null),'code'],
  [1035,['.agents/skills/mado-delegator/scripts/agy-audit-dispatch.test.mjs','.agents/skills/mado-delegator/scripts/dispatch-agy-audit.sh','.agents/skills/mado-delegator/scripts/dispatch-audit.sh','.agents/skills/mado-delegator/scripts/dispatch-audit.test.mjs','.agents/skills/mado-delegator/scripts/fixtures/dispatch-agy-audit/fake-herdr-pane.cjs','.agents/skills/mado-delegator/scripts/fixtures/dispatch-agy-audit/live-narrow-box.txt','.agents/skills/mado-delegator/scripts/fixtures/dispatch-audit/fake-herdr.cjs'],Array(4).fill(null),'code'],
  [1039,['.agents/skills/mado-delegator/scripts/fixtures/fresh-codex/fake-herdr.cjs','.agents/skills/mado-delegator/scripts/fixtures/fresh-codex/harness.mjs','.agents/skills/mado-delegator/scripts/fresh-codex-dialog.test.mjs','.agents/skills/mado-delegator/scripts/fresh-codex-residue.test.mjs','.agents/skills/mado-delegator/scripts/start-fresh-codex.sh','.claude/tdd-guardian/config.json','.claude/tdd-guardian/plan-20261207-i1031.md','.claude/tdd-guardian/tests-20261207-i1031.md','scripts/tdd/swift-lane.test.mjs'],Array(5).fill(null),'code'],
  [1040,['App/CaptureHelper/CaptureThumbnail.swift','AppTests/Issue1036ThumbnailTooltipTests.swift'],Array(8).fill(null),'code'],
  [1041,['.agents/skills/mado-delegator/SKILL.md','AGENTS.md','docs/guide/feature-verification-guide.md'],Array(2).fill(null),'code'],
];
const legacyRecord = new Map([
  [965,'| 构建 | `main` 的 `8d12d7b5`（#963 合并后），签名 Debug |'],
  [974,'| 构建 | `main` 的 `aaab2084`（#972 合并后），签名 Debug |'],
  [979,'| `v003-batch-1203` | main `f220e63f`（#978 之后） |'],
  [988,'Build: the notarised rc.1 as installed, Mado 0.0.3, CFBundleVersion 2428 (no rebuild).'],
]);
test('historical PR replay uses real-shaped records and empty ledger hunks; legacy fields are not retroactive', () => {
  for (const [number,paths,trailers,expected] of replay) {
    const commits=trailers.map((trailer,index)=>({sha:`${number}-${index}`,message:trailer ? `Validated-by: ${trailer}` : 'Implemented-by: agent'}));
    const records=legacyRecord.has(number)?{[paths[0]]:legacyRecord.get(number)}:{};
    const result=checkPRKind({paths,commits,ledgerDiff:'',records,base:'c'.repeat(40)});
    assert.equal(result.kind,expected,`PR #${number}: ${result.reason}`);
    if (legacyRecord.has(number)) assert.match(result.reason,/Tested-source-SHA/,`PR #${number} is pre-rule`);
    else assert.equal(result.ok,true,`PR #${number}: ${result.reason}`);
  }
});

test('fix1 ledger status parser handles escaped and code-span pipes before status', () => {
  for (const capability of ['fit \\| fill', '`fit | fill`', 'fit \\| `fill | crop`']) {
    const before=`-| VIEW-01 | ${capability} | Partial | 单元 | P1-01 | x | verify |`;
    const after=`+| VIEW-01 | ${capability} | Shipped | 真机 | P1-01 | x | verify |`;
    fail({...code,ledgerDiff:`${before}\n${after}`},/VIEW-01/);
  }
});
test('fix1 moving a Shipped row in either diff order is not a promotion', () => {
  const minus=row('-','Shipped'), plus=row('+','Shipped');
  for (const diff of [`${minus}\n${plus}`,`${plus}\n${minus}`])
    assert.equal(checkPRKind({...code,ledgerDiff:diff}).ok,true,diff);
});
test('fix1 trailer parsing rejects split values and prose examples', () => {
  fail({...valid,commits:[{sha,message:'docs: record\n\nValidated-by: tester\nrun=1'}]},/run=|Validated-by/);
  fail({...valid,commits:[{sha,message:'docs: record\n\nValidated-by: tester run=example\n\nThis was an example, not a trailer.'}]},/Validated-by/);
  fail({...code,commits:[{sha,message:'chore: explain\n\n  Validated-by: tester run=1'}]},/Validated-by/);
});
test('i1038 fix2 classifies both sides of cross-boundary renames', () => {
  for (const paths of [
    ['docs/ordinary.md', record],
    [record, 'docs/ordinary.md'],
  ]) fail({...valid,paths,records:{[record]:valid.records[record]}},/mixed PR.*docs\/ordinary\.md/);
});
test('i1038 fix2 applies rules only to unfolded final Git trailers', () => {
  for (const message of [
    'chore: explain\n\nValidated-by: tester run=example\n\nThis was an example, not a trailer.',
    'chore: explain\n\n  Validated-by: tester run=example\n\nMore explanation.',
  ]) assert.equal(checkPRKind({...code,commits:[{sha,message}]}).ok,true,message);
  fail({...code,commits:[{sha,message:'chore: explain\n\nValidated-by: tester run=run-1'}]},/Validated-by/);
  assert.equal(checkPRKind({...valid,commits:[{sha,message:'docs: record\n\nValidated-by: tester\n run=run-1'}]}).ok,true);
  fail({...valid,commits:[{sha,message:'docs: record\n\nValidated-by: tester run=run-1\n invalid'}]},/Validated-by/);
  fail({...valid,commits:[{sha,message:'docs: record\n\nValidated-by: tester run=run-1\nValidated-by: other run=run-2'}]},/Validated-by/);
});
test('fix1 renamed and replaced records use final HEAD records', () => {
  const old='docs/validation/old.md', next='docs/validation/new.md';
  assert.equal(checkPRKind({...valid,paths:[old,next],records:{[next]:valid.records[record]}}).ok,true);
  fail({...valid,paths:[old],records:{}},/docs\/validation|record/i);
  assert.equal(checkPRKind({...valid,paths:[old,next],records:{[next]:valid.records[record]}}).kind,'validation');
});
test('fix1 Shipped fields live in record and both SHAs are merged commits', () => {
  const paths=[record,'docs/feature-ledger.md'];
  const base='c'.repeat(40);
  const supported={...valid,paths,ledgerDiff:shipped,base,containsCommit:(a,b)=>[`${fix}:${sha}`,`${fix}:${base}`,`${sha}:${base}`].includes(`${a}:${b}`)};
  assert.equal(checkPRKind(supported).ok,true);
  fail({...supported,records:{[record]:`Tested-source-SHA: ${sha}`},body:`Fix-SHA: ${fix}`},/Fix-SHA|record/);
  fail({...supported,containsCommit:(a,b)=>a===fix&&b===sha},/Tested-source-SHA|base/);
  fail({...supported,containsCommit:(a,b)=>a===sha&&b===base},/Fix-SHA|base/);
});
test('fix1 non-Markdown validation data can accompany a valid Markdown record', () => {
  const data='docs/validation/measurements.tsv';
  assert.equal(checkPRKind({...valid,paths:[record,data],records:{...valid.records,[data]:'numbers only'}}).ok,true);
});
test('fix1 tested source must be a real base ancestor even without Shipped', () => {
  fail({...valid,containsCommit:()=>false},/Tested-source-SHA.*base/);
  fail({...valid,containsCommit:(a,b)=>a===sha&&b===valid.base},/Fix-SHA.*base/);
});
