# App union fixtures (#1140)

Real CI evidence, trimmed, for `scripts/ci/app-union.test.mjs`.

- `full-run-50242022182-1.log`: the `app-tests.log` of the complete single-job App lane run 50242022182 attempt 1
  (artifact `app-crash-evidence`). It keeps only the lane's own lines: the `app-lane` quarantine and known-flaky
  header, every `◇ Test … started.` line, the `hosted-app-lane result=` line and the final
  `Tests run: 1191, Failures: 0, Errors: 0, Skipped: 0`. The command was
  `grep -E '^(◇ Test .* started\.|app-lane|hosted-app-lane|Tests run:)' app-tests.log`. Its 1,191 started labels
  are exactly the labels of the f3f411bf inventory (`../app-groups/inventory-f3f411bf.json`) plus the 8 hosted tests.
  The tests split it into per-group logs by plan membership.
- `cleanup-50244684689-1-group-1.json`: the heavy-lock cleanup record from group 1 of the two-group pilot run
  50244684689 attempt 1.
- `hosted-process-50244684689-1.json`: the hosted lane `process.json` from the same pilot group.

`interleaved-50346652523-1-group-2.log` (#1140 fix1): lines 836–852 of App group 2's `app-tests.log` from hosted run
50346652523 attempt 1, verbatim. The lane's two `app-lane filter=` lines and its `Tests run:` line were written into
the middle of `◇ Test captureHelperWindowsDefaultOthersUnchanged() started.`, so the union saw that test as never started.
