import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// #1170 (#1145 step 2): owner-gates.test.mjs, agy-audit-dispatch.test.mjs and dispatch-audit.test.mjs each ran 100-185 s
// as one process and set the tail of the Node lane at --test-concurrency=4. Each is now a family: the original file plus
// sibling parts, cut along the existing case groups, with the shared fixtures in one helpers module (moved, not copied).
// This guard keeps the shape: every part exists, the helpers module registers no test (it would run once per part), no
// part re-declares a shared helper (a copy drifts from the original), and no part grows back past the line budget.
const LINE_BUDGET = 700;
const FAMILIES = {
  'owner-gates.helpers.mjs': ['owner-gates.test.mjs', 'owner-gates-preflight.test.mjs', 'owner-gates-rerun.test.mjs',
    'owner-gates-role.test.mjs',
    'owner-gates-separation.test.mjs', 'owner-gates-scans.test.mjs'],
  'agy-audit-dispatch.helpers.mjs': ['agy-audit-dispatch.test.mjs', 'agy-audit-dispatch-attempts.test.mjs',
    'agy-audit-dispatch-wrap.test.mjs', 'agy-audit-dispatch-glyphs.test.mjs'],
  'dispatch-audit.helpers.mjs': ['dispatch-audit.test.mjs', 'dispatch-audit-freshness.test.mjs', 'dispatch-audit-adopt.test.mjs',
    'dispatch-audit-fallback.test.mjs'],
};
const read = name => fs.readFileSync(new URL(`./${name}`, import.meta.url), 'utf8');
const exists = name => fs.existsSync(new URL(`./${name}`, import.meta.url));
const escape = s => s.replace(/[$]/g, '\\$');

for (const [helpers, parts] of Object.entries(FAMILIES)) {
  test(`#1170 ${helpers} family: parts exist, shared helpers live only in the helpers module, each part within ${LINE_BUDGET} lines`, () => {
    assert.ok(exists(helpers), `${helpers} is missing`);
    const shared = read(helpers);
    assert.doesNotMatch(shared, /^test(?:\.(?:skip|only|todo))?\(/m, `${helpers} registers a test; it would run once in every part`);
    const names = [...shared.matchAll(/^export (?:async )?(?:function\*? ?|const |let |class )([A-Za-z_$][\w$]*)/gm)].map(m => m[1]);
    assert.ok(names.length > 0, `${helpers} exports nothing`);
    for (const part of parts) {
      assert.ok(exists(part), `${part} is missing`);
      const text = read(part);
      const lines = text.split('\n').length;
      assert.ok(lines <= LINE_BUDGET, `${part} has ${lines} lines (budget ${LINE_BUDGET}); cut it along its case groups`);
      for (const name of names) {
        const redeclared = new RegExp(`^(?:export )?(?:(?:async )?function\\*? ?${escape(name)}\\(|(?:const|let|var) ${escape(name)}\\b|class ${escape(name)}\\b)`, 'm');
        assert.doesNotMatch(text, redeclared, `${part} re-declares ${name} from ${helpers}; import it instead`);
      }
    }
  });
}
