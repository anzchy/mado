import test from 'node:test';
import assert from 'node:assert/strict';
import { checkPRKind } from './pr-kind-lint.mjs';

const sha = 'a'.repeat(40), fix = 'b'.repeat(40);
const record = 'docs/validation/P-device.md';
const valid = { paths: [record], commits: [{sha, message:'Validated-by: tester run=run-1'}], ledgerDiff:'', body:'', records:{[record]:`Tested-source-SHA: ${sha}\nFix-SHA: ${fix}`}, containsCommit: () => true };
const code = { ...valid, paths:['scripts/tool.mjs'], commits:[{sha,message:'Implemented-by: agent'}], records:{} };
const row = (sign, status) => `${sign}| VIEW-01 | viewer | ${status} | 单元 | P1-01 | x | verify |`;
const shipped = `${row('-', 'Partial')}\n${row('+', 'Shipped')}`;
const fail = (input, pattern) => { const result=checkPRKind(input); assert.equal(result.ok,false); assert.match(result.reason,pattern); };

test('classifies final paths; empty, mixed and ledger-only', () => {
  assert.equal(checkPRKind(valid).kind,'validation');
  assert.equal(checkPRKind(code).kind,'code');
  assert.equal(checkPRKind({...code,paths:['docs/feature-ledger.md']}).kind,'code');
  fail({...valid,paths:[]},/empty/i);
  fail({...valid,paths:[record,'App/X.swift']},/App\/X.swift/);
  fail({...valid,paths:[record,'docs/feature-ledger.md']},/mixed|docs\/feature-ledger.md/i);
});
test('code commits and ledger promotions', () => {
  assert.equal(checkPRKind({...code,ledgerDiff:row('+','Shipped')}).ok,false);
  assert.equal(checkPRKind({...code,ledgerDiff:`${row('-','Shipped')}\n${row('+','Shipped')}`}).ok,true);
  fail({...code,commits:[...code.commits,{sha:fix,message:'Validated-by: tester run=1'}]},/bbbbbbbb|Validated-by/);
  fail({...code,paths:['scripts/tool.mjs',record]},/docs\/validation/);
  fail({...code,ledgerDiff:shipped},/VIEW-01/);
});
test('validation commits and Shipped source provenance', () => {
  assert.equal(checkPRKind(valid).ok,true);
  fail({...valid,commits:[{sha,message:'no trailer'}]},/aaaaaaaa|Validated-by/);
  fail({...valid,commits:[{sha,message:'Validated-by: tester'}]},/aaaaaaaa|run=/);
  fail({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped,records:{}},/docs\/validation\/P-device.md|source/i);
  fail({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped,containsCommit:()=>false},/bbbbbbbb|fix/i);
  assert.equal(checkPRKind({...valid,paths:[record,'docs/feature-ledger.md'],ledgerDiff:shipped}).ok,true);
  fail({...valid,paths:['docs/feature-ledger.md'],ledgerDiff:shipped},/VIEW-01|validation/i);
});
