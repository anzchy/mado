# Releasing Mado

A release is a tag push. [`.github/workflows/release.yml`](../../.github/workflows/release.yml) builds, signs, notarises and packages Mado. The artifact is `Mado-<version>.dmg`, containing `Mado.app`. It then opens a **draft** GitHub release and an **appcast pull request**. Nothing reaches users until the owner publishes the draft and merges the PR (spec #212, #222). A manual rehearsal uses the same signed-build verification steps before tagging, without creating release artifacts on GitHub.

## Before the first release

- The repository owner enables **Allow GitHub Actions to create and approve pull requests** under **Settings → Actions → General**. This permits the workflow token to open the appcast PR; the workflow retains `pull-requests: write`. The workflow does not change this repository setting or approve/merge the PR.
- The `release-signing` environment exists as described in [Signing secrets](#signing-secrets), and the secrets wizard has run: `.agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh`. That puts these into the environment's secrets: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and `SPARKLE_ED_PRIVATE_KEY`. It also sets the repository variable `DEVELOPMENT_TEAM`. The workflow reads nothing else. See the [apple-developer-setup skill](../../.agents/skills/apple-developer-setup/SKILL.md).
- `MARKETING_VERSION` in `project.yml` is the version you are releasing (0.0.1).
- The commit to release is on `main`, and CI is green on it.
- Complete the repository rename to `anzchy/mado` (#554) before the first release. Mado’s configured feed URL, `https://raw.githubusercontent.com/anzchy/mado/main/appcast-mado.xml`, is usable only after that rename; verify the actual response before rollout. `appcast-mado.xml` is Mado’s separate feed and starts without Picsee entries. `appcast.xml` stays frozen as Picsee’s feed with its existing entries; never add Mado entries there.

## Cut a release candidate

Before creating a tag, ask the owner to approve a rehearsal, then dispatch it against the exact commit to release:

```sh
git rev-parse HEAD # copy the full SHA after confirming this is the intended release commit
gh workflow run release.yml --repo anzchy/mado --ref main -f commit_sha=<full-sha> -f version=<version>
gh run list --repo anzchy/mado --workflow release.yml --event workflow_dispatch --limit 5
gh run view <run-id> --repo anzchy/mado --log
```

Select **Release → Run workflow** on `main` in Actions if using the web UI. Enter the full commit SHA and its `MARKETING_VERSION`. The optional `notarize_app` input also submits and staples the app; the default stops after the signed entitlement, product identity and package checks. The selected commit may be on a scratch branch for a deliberate failing check. The workflow runs only in `anzchy/mado`, requires the SHA to be reachable from a branch of this repository, and deletes its temporary signing keychain even when a check fails. It does not create or move tags, draft releases, appcast branches or PRs. Confirm the rehearsal passes before pushing a release tag; a rehearsal does not replace the tag commit's green `main` CI requirement.

The workflow definition comes from the dispatched `--ref` (use `main` above), while the selected commit supplies its own local composite actions, build phases and release-check scripts. Those run with the Developer ID identity unlocked. A `commit_sha` from before #861, which predates `scripts/release/release-build.sh`, cannot be rehearsed with today's workflow: the input check stops with that message. Review the exact selected commit before approving a secret-bearing rehearsal, especially a scratch branch; branch reachability prevents a fork-only SHA, but does not make branch code trusted. The shared job still has `contents: write` and `pull-requests: write` for the tag path; checkout does not persist those credentials for a rehearsal. The job runs in the `release-signing` environment. Once the environment is configured as in [Signing secrets](#signing-secrets), every run, rehearsal or tag, waits for the owner's approval before it starts, and a dispatch from any branch other than `main` is refused. Until then the environment has no rules (see step 1 of the owner checklist). Run rehearsals sequentially: the shared concurrency group allows one running and one pending run, and a third dispatch can cancel the pending run.

```sh
git switch main && git pull
git tag -a mado-v0.0.1-rc.1 -m "Mado 0.0.1 rc.1"
git push origin mado-v0.0.1-rc.1
```

The tag release path triggers only on `mado-v*` tags, including release candidates such as `mado-v0.0.1-rc.N` and the final `mado-v0.0.1` (#547, ADR-0017). The tag run fails before building if:
- the tag isn't on `main`;
- the tag's version differs from `MARKETING_VERSION`;
- `DEVELOPMENT_TEAM` is unset.

The build number is the tag commit's commit count (`git rev-list --count`), so builds increase with `main`.

Before signing, the workflow requires green `Walking skeleton` and `App tests` on the tag commit. It checks the newest `ci.yml` push run on `main` (greatest run ID), using each job's latest execution. Earlier successes retained when only failed jobs were rerun count only when the final confirmed run is successful. Dispatch runs do not count; missing, skipped, incomplete or non-success jobs and API errors block the release. If `App tests` flaked, rerun that failed job on the same commit, then rerun the release using the same-tag recovery below; if a fix needs a new commit, wait for its CI and follow the tag re-push instructions.

If the tag is pushed before its commit's CI has completed, the release fails with “not completed”; once CI is green, choose “Re-run all jobs” on the same tag's release run.

## Signing secrets

The six signing secrets live in the `release-signing` environment, not as repository secrets (#910): `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and `SPARKLE_ED_PRIVATE_KEY`. `DEVELOPMENT_TEAM` is not secret and stays a repository variable.

The environment, under **Settings → Environments → `release-signing`**:
- **Required reviewers:** the owner. Leave **Prevent self-review** off: the owner is the only reviewer and also pushes the tags.
- **Deployment branches and tags:** **Selected branches and tags**, with the branch rule `main` and the tag rule `mado-v*`. A tag run deploys from its tag; a rehearsal deploys from the dispatched `--ref`, which must be `main`.
- **Allow administrators to bypass configured protection rules:** off, so the owner's own account also goes through the review.

The release job in `release.yml` declares `environment: release-signing`. If a run reaches that job before the environment exists, GitHub creates the environment automatically with no protection rules, and the job runs without review. Once the environment is configured as above, GitHub holds the job as **Waiting** until the owner opens the run and chooses **Review deployments → Approve and deploy**; only then does it get a runner and the secrets. Its 90-minute timeout starts after approval. No other job may use a signing secret, and no secret-free job may declare the environment (checks, the PR-time Release build in `ci.yml`): `scripts/agents/signing-environment.mjs` fails the Agent tooling lane in either case.

The approval is the owner's own click in the GitHub web UI. An agent never approves or rejects a deployment, never calls the `pending_deployments` API, and never edits the environment or its secrets, even with a gh login that could.

### Rotation

A rotation replaces a value in the environment; it never creates a repository secret.
- Run the [setup wizard](../../.agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh) and answer **n** to "keep" for the stage being replaced, or set one value by hand: `gh secret set <NAME> --env release-signing -R anzchy/mado` (gh reads the value from the prompt or standard input; never pass it as an argument).
- Then check that no repository-level copy came back: `gh secret list -R anzchy/mado` lists none of the six, and `gh secret list --env release-signing -R anzchy/mado` lists all six.
- The next release run waits for approval like any other. What to renew and when is in the [apple-developer-setup skill](../../.agents/skills/apple-developer-setup/SKILL.md).

### Moving the six secrets (owner checklist)

GitHub never shows a stored secret's value, so neither the agent nor the owner can copy one across. The owner re-enters each value from where it comes from. These are the same credentials: do not create a new certificate, Sparkle key or Apple ID. Run no signing workflow until the owner confirms that the last step is done.

1. Before merging #910, and before any release run (rehearsal or tag), create or open **Settings → Environments → `release-signing`** and set the three rules above. If GitHub already auto-created it (a workflow referenced it first, which leaves it without rules), configure it instead of creating a second one. Until this step is done, the approval described above does not exist.
2. Run the updated wizard in migration mode (it writes only to the environment): `.agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh --migrate`. Migration mode never tells you to create a certificate, app-specific password or Sparkle key; it stops when an existing one is missing. Without `--migrate` the wizard is the first-time setup and includes the create steps.
   - Stage 2 (no secret): finds the existing Developer ID Application identity, then looks up the existing Sparkle key in the login keychain (account `picsee`) and compares its public half with `SUPublicEDKey` in `App/Info.plist`, before storing any secret. It does this also when the environment already holds `SPARKLE_ED_PRIVATE_KEY`. Run the wizard from the repository root so it finds that file. If the identity, the plist key or the Sparkle key is missing, or the halves differ, it stops with nothing stored: installed copies would reject every update signed with another key.
   - Stage 3 (`DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `KEYCHAIN_PASSWORD`): export the **existing** Developer ID Application certificate from the login keychain; do not create a new one in Xcode. The export password can be new. `KEYCHAIN_PASSWORD` gets a fresh random value: it only protects the runner's temporary keychain, so a new value changes nothing.
   - Stage 4 (`APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`): paste the existing app-specific password from your password manager instead of generating one. Only if it is lost, generate a new one and revoke the old one on account.apple.com.
   - Stage 5 (`SPARKLE_ED_PRIVATE_KEY`): exports the key that stage 2 checked and stores it. Migration overwrites the Sparkle secret from the validated key; there is no keep choice. GitHub never shows a stored value, so a secret already in the environment could hold another key that installed copies reject.
   - Migration offers no keep choice for any secret: it overwrites all six, also on a re-run after an interruption. Only the Sparkle key has a public half to check against; the certificate and notarisation secrets are re-entered as in stages 3 and 4.
3. Delete the repository-level copies: `gh secret delete <NAME> -R anzchy/mado` for each of the six.
4. Check: `gh secret list -R anzchy/mado` lists none of the six; `gh secret list --env release-signing -R anzchy/mado` lists all six.
5. Tell the delegator that the move is done. The rehearsal on #910 (owner approval per run) then has to wait for your review and pass with the environment's values only.

## Credentials on the runner

The six secrets reach only the steps that use them, through step environment variables. GitHub masks their values in logs. Four of them, the Apple ID and three passwords, still appear as **process arguments** while a command runs, because the tools take them no other way in a non-interactive job:
- The Apple ID and the app-specific password reach the process arguments of `xcrun notarytool submit` and `notarytool log`. That is the Apple ID + app-specific password contract chosen for #222. Without `--password`, notarytool prompts on a terminal, which a runner doesn't have. A keychain profile would need the same password on the command line to create it.
- The keychain password and the .p12 password reach the process arguments of `security create-keychain`, `unlock-keychain`, `import` and `set-key-partition-list`.

Another process on the same machine could read them from the process list while those commands run. The GitHub-hosted macOS runner is single-tenant and ephemeral: one job per fresh virtual machine, discarded afterwards. So the exposure is limited to this job's own processes. The workflow runs on tags or manual dispatch in this repository, never on pull requests or fork repositories; the rehearsal also requires the selected SHA to be on one of this repository's branches.

Other measures:
- The Sparkle EdDSA key never appears in arguments: `sign_update` reads it on standard input.
- Temporary files (the decoded .p12, the keychain, the notarisation zip) are created with `umask 077`.
- The .p12 is deleted right after import.
- Each secret variable is unset right after its last use, so later commands in its step don't inherit it: `DEVELOPER_ID_P12_BASE64` after decoding, `DEVELOPER_ID_P12_PASSWORD` after import, `KEYCHAIN_PASSWORD` after `set-key-partition-list`, `APPLE_ID` and `APPLE_APP_SPECIFIC_PASSWORD` after `notarize.sh` (before stapling and `spctl`), and `SPARKLE_ED_PRIVATE_KEY` after `sign_update` (before git, node and gh).
- The last step deletes the keychain and fails the run if it can't.
- A runner that is killed outright skips that step; its virtual machine is discarded anyway.

## What the run does

1. **Release build:**
   - Signed with the team's Developer ID Application certificate, from a temporary keychain that is deleted at the end of every run.
   - Hardened runtime on.
   - `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, so there is no `get-task-allow`.
   - Stripped, so the binary carries no build-machine paths.
2. Sparkle 2.10.0's `LICENSE` is copied to `Contents/Resources/ThirdPartyNotices/Sparkle-2.10.0-LICENSE.txt`. It comes from the release tools tarball pinned by SHA-256 and includes Sparkle's external licences.
3. **Re-signing:** Sparkle's helpers are re-signed with Developer ID in the order Sparkle's sandboxing documentation gives: Installer.xpc, Downloader.xpc, Autoupdate, Updater.app, then the framework. The app is signed last, followed by `codesign --verify --deep --strict`.
4. **Checks on the signed app, before anything is sent to Apple:**
   - `node scripts/release/check-entitlements.mjs <app> --configuration release --expect-bundle-id io.github.anzchy.mado`: exactly ADR-015's five entitlements, including `io.github.anzchy.mado-spks` and `io.github.anzchy.mado-spki`, and the expected Mado bundle ID. It also checks the embedded Capture helper (`Contents/Library/LoginItems/MadoCaptureHelper.app`, required in Release) against its exact set: sandbox, Downloads and user-selected read-write, app-scope bookmarks and the shared App Group (#861).
   - `node scripts/name-checks/built-product.mjs <app> --release`: Mado product identity and the exact configured Mado feed URL.
   - `node scripts/release/check-package.mjs <app> --require-sparkle-licence --expect-version … --expect-build …`. It fails on research, prototype or evidence files, credentials, private photos, scripts, documents or build paths. It also checks that the Sparkle Info.plist keys keep the second-launch question and send no system profile, that the version and build are right, and that the licence is present.
5. **App notarisation:** the app is notarised (`notarytool submit --wait`, Apple ID with an app-specific password), stapled and validated.
6. **DMG:**
   - `Mado-<version>.dmg` holds the stapled `Mado.app` and an Applications link (`hdiutil`, APFS, lzfse).
   - It is signed, notarised, stapled and validated.
   - `spctl` assesses both the DMG and the app.
7. **Draft release** `mado-v0.0.1-rc.N`:
   - Assets: `Mado-0.0.1.dmg` and `Mado-0.0.1.dmg.sha256`.
   - Notes rendered from [`notes-template.md`](notes-template.md): Mado names, checksum, privacy statement, a placeholder for what's new, and the workflow's warning that settings, recent folders and folder grants do not carry over from the former app.
   - rc tags are marked pre-release.
8. **Appcast PR:**
   - The DMG is signed with Sparkle's EdDSA key, which reaches `sign_update` only on standard input.
   - `scripts/release/appcast.mjs` adds the item only to `appcast-mado.xml` on a new branch `appcast-mado/<tag>`.
   - A PR to `main` is opened with title `release(appcast): mado <version> (<build>) for <tag>`. The PR changes only `appcast-mado.xml`; Picsee’s frozen `appcast.xml` is untouched.
   - Before pushing the branch, `scripts/release/appcast-pr-body.mjs` writes the rollout warning, owner check-trigger instruction, Gates table, `Device-Smoke` and `Ledger-Gardener` metadata, then the unchanged PR-body lint validates the body against `origin/main`. A generation or validation failure stops before any push or PR call. Native/UI/ledger checks are marked inapplicable with reasons; `NOT RUN` reasons describe the state at body generation, without borrowing PASS results from the tag commit. `Ledger-Gardener: DAILY <base7>..<head7> (covered by the daily sweep)` uses the fetched `origin/main` and committed appcast HEAD; it follows the daily-sweep convention and does not claim that a sweep ran during release. Both creation and an already-open PR use that body file. A rerun refreshes the existing PR body through `gh pr edit --body-file`.

The build, the Sparkle tools download, the licence copy and the three checks are defined once, in [`scripts/release/release-build.sh`](../../scripts/release/release-build.sh) (#861). Each release step calls one subcommand of it.

## Pull-request Release build

CI's **Release build (ad-hoc)** job runs the same script on a pull request that changes what decides the shipped app's contents or entitlements:
- the project definition;
- any entitlement file;
- the Capture helper target;
- non-Swift files under `App/` or the package sources (XcodeGen and SwiftPM bundle them);
- the package manifest and pins;
- the release and name-check scripts, and the classifier `scripts/ci/native-inputs.mjs`;
- the Xcode setup action, or the CI or release workflow.

Paths match in any case, because the macOS checkout is case-insensitive. The filter is [`scripts/release/release-contents.mjs`](../../scripts/release/release-contents.mjs). It is applied by the Native inputs classifier from the trusted base commit, so a pull request cannot loosen it.

The job builds Release ad-hoc signed (`CODE_SIGN_IDENTITY=-`), with no identity and no secrets, then runs the entitlement, product-identity and package checks. Its version is `MARKETING_VERSION` and its build number is the commit count, as on the tag path.

An ad-hoc build cannot show Developer ID signatures and their `_CodeSignature` entries, Sparkle's re-signed helpers, secure timestamps, notarisation, stapling or Gatekeeper. The signed rehearsal above covers the signatures, the re-signed helpers and the timestamps; it covers notarisation and stapling only when `notarize_app` is set, and Gatekeeper (`spctl`) is checked only on the tag run. The job prints that limit in its log and job summary.

Other pull requests, pushes and dispatches skip the job at the job level. A skipped job reports as skipped, not pending, so it never blocks a merge and costs no runner time.

To run the same build and checks locally, from the worktree root in bash or zsh. The build runs under `scripts/heavy-lock.sh`, as on the shared Mac it must. Each step's values are read from `$GITHUB_ENV` as data, not run as shell code, so a path with spaces works. The block stops at the first failing step and exits non-zero:

```sh
(
  set -eu
  export RUNNER_TEMP="$PWD/.build/release-runner"
  export GITHUB_ENV="$RUNNER_TEMP/env"
  mkdir -p "$RUNNER_TEMP"
  : > "$GITHUB_ENV"
  load() { while IFS= read -r line; do export "${line%%=*}=${line#*=}"; done < "$GITHUB_ENV"; }
  scripts/release/release-build.sh version; load
  scripts/release/release-build.sh sparkle-tools; load
  scripts/heavy-lock.sh scripts/release/release-build.sh build ad-hoc; load
  for step in licence check-entitlements check-identity check-package; do
    scripts/release/release-build.sh "$step"
  done
)
```

## What the owner does

1. **Trigger the appcast PR checks as a human.** After every workflow create or update, close and reopen the appcast PR once as yourself (or push a commit as a human). GITHUB_TOKEN suppresses pull_request workflows for bot create/edit events; a human body edit alone does not start CI. Reopening starts both PR body Gates and CI. Wait for PR body Gates and CI to pass before publishing or merging.
2. **Check the draft on the MacBook test user:**
   - Download the DMG from the draft release.
   - Check `shasum -a 256` against the notes.
   - Open the DMG, drag Mado into Applications and launch it. Gatekeeper must not warn.
   - Edit the notes' "What is in this version".
3. **Publish the draft.** The appcast's enclosure URL only works once the release is public.
4. **Decide on the appcast PR.** Merging an appcast PR offers that build to every installed copy that has update checks on, in Mado, as soon as `appcast-mado.xml` lands on `main` at the configured `SUFeedURL`. This does not offer Mado to installed Picsee; `appcast.xml` remains frozen. GitHub's pre-release flag does not filter updates. For a release candidate, close the appcast PR unless you mean a general rollout. For a build meant for everyone, merge it after publishing.
5. **Promote to final:** when an rc is good, tag `mado-v0.0.1` on the same or a later `main` commit and repeat.

The appcast PR changes only `appcast-mado.xml`; the human trigger above is required after each bot update to run its checks. Picsee’s `appcast.xml` and `v0.0.1` release remain frozen history (#547).

## When a run fails

The run stops at the first failing step and always tries to delete its keychain. Nothing a run creates is ever published. What exists on GitHub afterwards depends on where it stopped:

| Stopped at | Draft release `<tag>` | Branch `appcast-mado/<tag>` | Appcast PR |
|---|---|---|---|
| anything before "Create the draft release" (version check, build, signing, checks, notarisation, DMG, checksum) | no | no | no |
| "Create the draft release" | maybe: a draft with missing assets if an upload failed | no | no |
| "Sign the update and open the appcast PR", before the push | yes | no | no |
| the same step, after the push (e.g. PR creation refused) | yes | yes | no |
| finished | yes | yes | yes |

Apple keeps the notarisation submissions; they need no clean-up.

**Same tag, same commit** (a flaky step, an expired credential you have since replaced):

1. If a **draft** `<tag>` exists, delete it. Never do this to a published release:
   ```sh
   gh release view <tag> --json isDraft --jq .isDraft   # must print true
   gh release delete <tag> --yes                        # keeps the git tag
   ```
2. Leave `appcast-mado/<tag>` and its PR as they are. The rerun rebuilds the branch from `main` with the new DMG's signature. It replaces only that branch, with `--force-with-lease` pinned to what it just read, and updates the open PR instead of opening a second one.
3. In Actions, open the failed run and choose **Re-run all jobs**. That reruns the same tag and commit.

**Same tag, new commit** (the fix had to land on `main` first):

1. Delete the draft as above.
2. Move the tag:
   ```sh
   git push --delete origin <tag> && git tag -d <tag>
   git tag -a <tag> -m "…" <fixed commit on main>
   git push origin <tag>
   ```
3. `appcast-mado/<tag>` and its PR may stay; the new run replaces the branch and reuses the PR. To remove them instead: `gh pr close <number>`, then `git push --delete origin appcast-mado/<tag>`.

**Or skip the tag:** cut `rc.N+1`, then close the old appcast PR and delete its branch. This is the safest choice for a release candidate. For the one final `mado-v0.0.1` tag, use the same-tag path.

Never edit or delete a **published** release's DMG: Sparkle verifies the EdDSA signature in the appcast against it. A bad published build is replaced by a newer one.
