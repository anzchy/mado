// The #1258 rule for "a run ended with a complete passing Swift Testing summary", shared by
// scripts/tdd/unit-locked.mjs (a Package part ran tests) and scripts/ci/test-watchdog.mjs (#1263 outcome line).
//
// #1258 fix2 F1: only the last line that starts a run summary counts, and it must be a complete passing one, anchored at
// both ends (✔ or ━, singular or plural, optional "with N known issue(s)", final full stop). A later failed or cut-off
// summary is never rescued by an earlier good one. A test that prints a perfect copy of the summary last is out of scope.
export const summaryStart = /^(?:\S+ )?Test run with\b/;
export const passingSummary = /^[✔━] Test run with (\d+) tests? in \d+ suites? passed after \d+(?:\.\d+)? seconds?(?: with [1-9]\d* known issues?)?\.$/;

/** The last line of `lines` that starts a Swift Testing run summary (trailing CR removed), or undefined. */
export function lastSummary(lines) {
  return lines.map(line => line.replace(/\r$/, '')).filter(line => summaryStart.test(line)).at(-1);
}

/** Why `lines` do not end with a complete passing summary of at least one test, or null when they do. */
export function noTestsReason(lines) {
  const last = lastSummary(lines);
  if (last === undefined) return 'no completed Swift Testing summary in its log';
  const summary = passingSummary.exec(last);
  if (!summary) return `its last Swift Testing summary is not a complete passing one: ${last}`;
  return Number(summary[1]) > 0 ? null : 'its Swift Testing summary counts 0 tests';
}
