// #1130 pilot. Run from the pinned product checkout.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {resolve,dirname} from 'node:path';
import {pathToFileURL} from 'node:url';
const {hostedTestNames,parseHostedResult} = await import(pathToFileURL(resolve('scripts/tdd/hosted-app-lane.mjs')));
const pin = process.env.SOURCE_SHA;
const text = path => readFileSync(path,'utf8');
const json = path => JSON.parse(text(path));
const same = (a,b,reason) => assert.deepEqual([...a].sort(),[...b].sort(),reason);
const inventory = json(new URL('app-groups.json',import.meta.url));
assert.ok(Object.hasOwn(inventory,pin),'unlisted revision');
const {source,groups,hosted} = inventory[pin];
assert.equal(source,pin);
assert.equal(process.env.SOURCE_SHA,pin);
same(hosted,hostedTestNames,'hosted inventory');
same(Object.keys(groups),['2'],'group counts');
const all = groups[2].flat();
assert.ok(all.every(s=>typeof s==='string' && /^[A-Za-z_]\w*\((?:[A-Za-z_]\w*:)*\)$/.test(s)));
assert.equal(new Set(all).size,all.length,'duplicate test');
for (const [n,parts] of Object.entries(groups)) {
  assert.equal(parts.length,Number(n));
  assert.ok(parts.every(part=>Array.isArray(part) && part.length));
  same(parts.flat(),all,'membership');
  assert.ok(parts.some(part=>hosted.every(s=>part.includes(s))),'single hosted owner');
}
const [mode,count,index,...args] = process.argv.slice(2);
assert.ok(count==='2' && /^[123]$/.test(index) && Number(index)<=Number(count),'bad group');
const selection = groups[count][index-1];
const filter = '[./](?:'+selection.map(s=>s.replace(/[()]/g,'\\$&')).join('|')+')$';
const ownsHost = selection.includes(hosted[0]);
const retained = selection.filter(s=>!hosted.includes(s));

function verifyHost(out,err) {
  const markers = [...out.matchAll(/^hosted-app-lane result=(.+)$/gm)];
  assert.equal(markers.length,Number(ownsHost),'hosted result count');
  if (!ownsHost) return [out,err];
  const [,path] = markers[0];
  const dir = dirname(path);
  assert.equal(dirname(dir),resolve('.build'));
  assert.equal(path,resolve(dir,'result.xcresult'));
  const proc = json(resolve(dir,'process.json'));
  assert.equal(proc.resultPath,path);
  assert.equal(proc.hostCleanup,'complete');
  same(proc.selected,hosted,'hosted selection');
  const raw = text(resolve(dir,'execution.log'));
  const result = parseHostedResult({...proc,stdout:raw,stderr:''},json(resolve(dir,'summary.json')),json(resolve(dir,'tests.json')),hosted);
  assert.ok(result.reliable && result.status===0 && result.count===hosted.length,'hosted first result');
  // The lane forwards the original streams and saves stdout + newline + stderr.
  const before = out.slice(0,markers[0].index);
  for (let i=raw.indexOf('\n',Math.max(0,raw.length-err.length-1)); i>=0; i=raw.indexOf('\n',i+1)) {
    if (before.endsWith(raw.slice(0,i)) && err.endsWith(raw.slice(i+1)))
      return [before.slice(0,before.length-i)+out.slice(markers[0].index),err.slice(0,err.length-raw.length+i+1)];
  }
  assert.fail('hosted logs do not match');
}

function verify(outFile,errFile,resultFile,runId) {
  assert.ok(runId?.trim());
  const expected = {version:1,runId,complete:true,attempts:1,status:0,filter,retryEnabled:false,defaultQuarantine:true,
    groups:{...(retained.length?{unhosted:0}:{}),...(ownsHost?{hosted:0}:{})}};
  assert.deepEqual(json(resultFile),expected,'direct successful App result required');
  const out = text(outFile), err = text(errFile);
  assert.doesNotMatch(out+'\n'+err,/app-lane: first-attempt failures:|retrying once|skipped-permission=/);
  const [stdout,stderr] = verifyHost(out,err);
  const clean = (stdout+'\n'+stderr).replace(/\x1b\[[0-9;]*m/g,'').replace(/\r/g,'');
  const lines = re => [...clean.matchAll(re)].map(m=>m[1]);
  assert.deepEqual(lines(/^(Tests run:.*)$/gm),['Tests run: '+selection.length+', Failures: 0, Errors: 0, Skipped: 0']);
  same(lines(/^◇ Test (?!run started\.|case passing )(.+) started\.$/gm),retained,'started IDs');
  same(lines(/^✔ Test (?!run with )(.+?) (?:with \d+ test cases? )?passed after /gm),retained,'passed IDs');
  assert.doesNotMatch(clean,/^[✘➜] Test /m);
  assert.equal(lines(/^(◇ Test run started\.)$/gm).length,Number(retained.length>0));
  assert.deepEqual(lines(/^✔ Test run with (\d+) tests? in \d+ suites? passed after /gm),retained.length?[String(retained.length)]:[]);
  console.log(JSON.stringify({source,runId,count:Number(count),index:Number(index),ownsHost,passed:selection.length,labels:selection}));
}
if (mode==='select' && !args.length) process.stdout.write(filter);
else if (mode==='verify' && args.length===4) verify(...args);
else assert.fail('expected select count index or verify count index stdout stderr result runId');
