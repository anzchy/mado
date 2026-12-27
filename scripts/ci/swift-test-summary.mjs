// #1263 stub (Stub-For: i1263-WI-2): the #1258 "last complete passing Swift Testing summary" rule, shared by
// scripts/tdd/unit-locked.mjs and scripts/ci/test-watchdog.mjs. Signatures only.
export const summaryStart = /(?!)/;
export const passingSummary = /(?!)/;
/** The last line of `lines` that starts a Swift Testing run summary (trailing CR removed), or undefined. */
export function lastSummary(lines) { throw Error('stub: lastSummary'); }
/** Why `lines` do not end with a complete passing summary of at least one test, or null when they do. */
export function noTestsReason(lines) { throw Error('stub: noTestsReason'); }
