import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// #1170 (#1145 step 2): owner-gates.test.mjs, agy-audit-dispatch.test.mjs and dispatch-audit.test.mjs each ran 100-185 s
// as one process and set the tail of the Node lane at --test-concurrency=4. Each is now a family: the original file plus
// sibling parts, cut along the existing case groups, with the shared fixtures in one helpers module (moved, not copied).
// This guard keeps the shape: every part exists, the helpers module registers no test (it would run once per part), no
// part re-declares a shared helper (a copy drifts from the original), and no part grows back past the line budget.
// #1172 (#1145 step 2, C3): scripts/tdd/unit-lane.test.mjs (93.5 s) and scripts/tdd/app-lane.test.mjs (63.8 s) joined
// as two more families, in their own directory.
const LINE_BUDGET = 700;
const DELEGATOR = '.agents/skills/mado-delegator/scripts';
const FAMILIES = [
  {issue: 1170, dir: DELEGATOR, helpers: 'owner-gates.helpers.mjs', parts: ['owner-gates.test.mjs', 'owner-gates-preflight.test.mjs',
    'owner-gates-rerun.test.mjs', 'owner-gates-role.test.mjs', 'owner-gates-separation.test.mjs', 'owner-gates-scans.test.mjs']},
  {issue: 1170, dir: DELEGATOR, helpers: 'agy-audit-dispatch.helpers.mjs', parts: ['agy-audit-dispatch.test.mjs',
    'agy-audit-dispatch-attempts.test.mjs', 'agy-audit-dispatch-wrap.test.mjs', 'agy-audit-dispatch-glyphs.test.mjs']},
  {issue: 1170, dir: DELEGATOR, helpers: 'dispatch-audit.helpers.mjs', parts: ['dispatch-audit.test.mjs',
    'dispatch-audit-freshness.test.mjs', 'dispatch-audit-adopt.test.mjs', 'dispatch-audit-fallback.test.mjs']},
  {issue: 1172, dir: 'scripts/tdd', helpers: 'unit-lane.helpers.mjs', parts: ['unit-lane.test.mjs', 'unit-lane-queue.test.mjs',
    'unit-lane-m1.test.mjs']},
  {issue: 1172, dir: 'scripts/tdd', helpers: 'app-lane.helpers.mjs', parts: ['app-lane.test.mjs', 'app-lane-discovery.test.mjs',
    'app-lane-filter.test.mjs', 'app-lane-hosted.test.mjs']},
];
const root = new URL('../../../../', import.meta.url);
const at = (dir, name) => new URL(`${dir}/${name}`, root);
const escape = s => s.replace(/[$]/g, '\\$');

for (const {issue, dir, helpers, parts} of FAMILIES) {
  test(`#${issue} ${helpers} family: parts exist, shared helpers live only in the helpers module, each part within ${LINE_BUDGET} lines`, () => {
    assert.ok(fs.existsSync(at(dir, helpers)), `${dir}/${helpers} is missing`);
    const shared = fs.readFileSync(at(dir, helpers), 'utf8');
    assert.doesNotMatch(shared, /^test(?:\.(?:skip|only|todo))?\(/m, `${helpers} registers a test; it would run once in every part`);
    const names = [...shared.matchAll(/^export (?:async )?(?:function\*? ?|const |let |class )([A-Za-z_$][\w$]*)/gm)].map(m => m[1]);
    assert.ok(names.length > 0, `${helpers} exports nothing`);
    for (const part of parts) {
      assert.ok(fs.existsSync(at(dir, part)), `${dir}/${part} is missing`);
      const text = fs.readFileSync(at(dir, part), 'utf8');
      const lines = text.split('\n').length;
      assert.ok(lines <= LINE_BUDGET, `${part} has ${lines} lines (budget ${LINE_BUDGET}); cut it along its case groups`);
      for (const name of names) {
        const redeclared = new RegExp(`^(?:export )?(?:(?:async )?function\\*? ?${escape(name)}\\(|(?:const|let|var) ${escape(name)}\\b|class ${escape(name)}\\b)`, 'm');
        assert.doesNotMatch(text, redeclared, `${part} re-declares ${name} from ${helpers}; import it instead`);
      }
    }
  });
}
