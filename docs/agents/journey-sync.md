# Journey-Sync PR declaration

Owner, 2026-12-05: 「如果更改了前端UI界面或者措辞，Check一下user journey html及对应的是否同步修改，之后更改界面的话，要增加一个类似的lint或者hook等类似机制，以同步更新user journey」

The PR-body CI check requires exactly one `Journey-Sync:` line when `App/Resources/Localizable.xcstrings` changes, a view/chrome Swift file under `App/` or `Packages/MadoKit/Sources/MadoMacUI/` changes, or an added line in `App/**/*.swift` contains a visible UI token. Removed-only token lines do not trigger it.

- `Journey-Sync: updated J5, states/capture-bar.html — described the changed capture path` requires a changed `design/prototypes/picsee-browser/states/journeys.html` or `states/*.html` file. Every named journey ID must exist in `journeys.html`; every named `states/<page>.html` must exist in the state manifest.
- `Journey-Sync: n/a (internal-refactor) — This rearranges helpers without changing a user flow.` accepts one of `internal-refactor`, `bugfix-no-flow-change`, `minor-layout-tweak`, `unused-or-debug-string`, with an explanation of at least 20 characters. It is disallowed when user-facing xcstrings keys changed. A user-facing key means any added or changed key in the catalog's `strings` object except a key marked `shouldTranslate: false`.

The separator before the explanation can be `—`, `–`, or `-`; spaces are required on both sides of every separator. A PR without a trigger needs no line; a stray line is accepted. On failure, the lint reports the trigger paths or keys and both valid forms.

Run `node scripts/agents/local-pr-lint.mjs --body-file /path/to/pr-body.md --base origin/main --expect <head-sha>` to check locally. Like CI, it executes the validator from the trusted base revision. CI's `pr-body-gates` job already calls that validator from `trusted/` while its working directory is the PR head, so the rule begins enforcing when it lands on main. Open #1012 and #1015 PRs are not blocked retroactively; they need a declaration only if this rule lands before them.
