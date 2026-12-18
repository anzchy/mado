---
name: ci-linux-preflight
description: Run the supplementary Agent tooling Linux preflight before pushing portable tooling changes, or reproduce a Linux-only CI failure. GitHub CI remains the binding result.
---

# Linux CI preflight

Use this before pushing changes matching `scripts/**/*.{mjs,cjs,js,py,sh,zsh}`, `.github/workflows/pr-body.yml`, hooks, this skill, `package*.json`, or test fixtures under `scripts/**/tests/`. Use it when a GitHub Linux job fails but macOS passes, and rerun after a rebase touching those paths. The result is supplementary PR evidence; GitHub CI is the only binding result.

| CI job | GitHub runner | Linux server preflight |
|---|---|---|
| Agent tooling | `ubuntu-latest` | yes; prior measured compatibility run: 274 s test time and peak RSS about 84 MB with git ≥ 2.36 |
| Design check | `ubuntu-latest` | later, after a measured run |
| PR body Gates, Native inputs, Package coverage, App tests, Walking skeleton | `ubuntu-latest` | no; Gates uses trusted-base validation; the rest classify or aggregate macOS outputs (App tests verifies the App group union, #1140) |
| Package tests ×2, Ledger HTML check, App build, App group 1 and 2, App host comparison | `macos-26` | no; owner gates on the Mac cover these locally |

## Run

1. Run local tests and commit the branch. Pass that exact PR head SHA to `.agents/skills/ci-linux-preflight/scripts/preflight.sh <sha> [--step-timeout seconds] [--deadline seconds]`. The script refuses tracked dirt unless `--allow-dirty` is given directly to `preflight.mjs run`. It tests the PR head, as the Agent tooling job does, rather than a merge result. Run only a commit you wrote or reviewed.
2. The default SSH alias is `mado-ci-linux`; `MADO_LINUX_HOST` may override it. The host is an unprivileged account with no sudo. The script makes a temporary ref and full-history bundle, transfers it with `rsync`, checks out the SHA detached, and verifies `HEAD`. On the host it maps checkout and setup-node to bundle and environment checks. It maps the workflow's package installation step to `provision-checked` and never executes its `sudo apt-get` command. It runs only `working-directory: pr-head` steps in workflow order under `bash -e {0}` with `env -i`.
3. Each attempt produces an immutable private summary under `~/.mado/ci-linux/<sha>/<UTC timestamp>-summary.txt`, plus a private raw log and a `latest` symlink. The summary includes the ordered step inventory, per-step exit, duration, peak RSS (or `unknown`), Node TAP and Python unittest totals, and host versions. The remote run uses a lock, a unique `~/ci/run.*` directory, a cleanup trap, per-step timeout (default 600 seconds), and a whole-run deadline (default 1200 seconds).
4. Check a stored summary with `node .agents/skills/ci-linux-preflight/scripts/preflight.mjs summary-check <summary-file> --expect-head <full-sha>`. A missing or duplicate `DONE`, missing totals, stale head, or changed workflow is invalid. The checker prints the PR line only for the expected head.
5. Put that line outside the PR Gates table: `Linux-Preflight (supplementary; GitHub required checks remain binding): <sha7> agent-tooling PASS|FAIL|TIMEOUT|NOT VERIFIED <details>`. Refresh or drop it on every re-push. A Linux pass never explains away red GitHub CI.

The host is Ubuntu 22.04; GitHub `ubuntu-latest` is Ubuntu 24.04. The server's 274-second test run is diagnostic and does not claim CI timing parity; GitHub's Agent tooling job timeout is five minutes. An unreachable host produces `NOT VERIFIED` and never blocks a merge.

## Reproduce a failed commit

Run `.agents/skills/ci-linux-preflight/scripts/preflight.sh repro <sha> [<sha>…] --cmd "node --test scripts/ci/example.test.mjs" [--expect fail,pass] [--step-timeout seconds] [--deadline seconds]`. The command may be `node --test <repo files>…`, `node <repo script> [plain arguments]`, or `python3 -m unittest <repo files>…`. It rejects shell syntax, option-looking script arguments, absolute paths, parent traversal, directories, missing files at any selected commit, and scripts inside this skill (which can reach SSH and rsync) before SSH. Review every commit first. `--expect` has one `fail` or `pass` value per commit. A mismatch exits 1 and a match exits 0. A busy lock, unreachable host, timeout, command-launch failure, signal death, or unconfirmed remote cleanup exits 75 with `NOT VERIFIED`; none can satisfy `--expect fail`.

The repro uses a full-history bundle, detached checkout with a HEAD check for each commit, `env-check.sh`, a separate HOME and TMPDIR inside the run directory, bounded setup and commands, and the same `~/ci/.lock`. It writes an immutable `*-repro-summary.txt` under `~/.mado/ci-linux/<first-sha>/` with each exit, duration and up to five failing test names, host kernel and Node version, and `DONE`. Validate with `node .agents/skills/ci-linux-preflight/scripts/preflight.mjs summary-check <summary-file> --expect-head <first-full-sha>`. The printed PR body lines have this form: `Linux-Repro (supplementary): <sha7> <command> FAIL|PASS|NOT VERIFIED overall=MATCH|MISMATCH|COMPLETE|NOT VERIFIED`. An unverified attempt prints `NOT VERIFIED` for every head. A Linux pass is never binding.

| CI failure | Linux reproducible? | Reason |
|---|---|---|
| Agent tooling portable Node/Python checks, including heavy-lock AC-4 | yes | Run the exact repo check at each commit; host and GitHub Ubuntu versions can differ. |
| Design check portable Node/Python checks, including the app-compare crash fixture | yes, one command at a time | Repro runs a named check, not the whole job or browser appearance. |
| PR body Gates, Native inputs, Package coverage, Walking skeleton | only a portable repo command | Workflow aggregation and trusted-base inputs need CI context. |
| Swift, AppKit, Vision, Package tests, App build and App groups, App host comparison, ledger HTML check on macOS | no | They require macOS frameworks, Xcode, or the app host. |

## Never

- Treat the server pass as binding, skip a required GitHub check, or use `--admin` because it passed.
- Change CI configuration or add a self-hosted runner for this preflight.
- Put an IP address, key path, or personal host path in the repository.
- Use `StrictHostKeyChecking=no`.
- Clone from GitHub on the host; use the commit bundle.
- Run a fork PR head or any commit you have not written or reviewed.
- Store tokens or credentials on the host, or bind test listeners outside loopback.
