import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

const root = new URL("../../", import.meta.url);
const workflow = readFileSync(new URL(".github/workflows/release.yml", root), "utf8");
const notarize = readFileSync(new URL("scripts/release/notarize.sh", root), "utf8");
const notes = readFileSync(new URL("docs/release/notes-template.md", root), "utf8");

const SECRETS = ["DEVELOPER_ID_P12_BASE64", "DEVELOPER_ID_P12_PASSWORD", "KEYCHAIN_PASSWORD", "APPLE_ID",
  "APPLE_APP_SPECIFIC_PASSWORD", "SPARKLE_ED_PRIVATE_KEY"];

test("release-node receipt runs entitlement, workflow, steps and appcast files directly", () => {
  const config = JSON.parse(readFileSync(new URL("../../.claude/tdd-guardian/config.json", import.meta.url), "utf8"));
  const lane = config.lanes.find(({ name }) => name === "release-node");
  assert.ok(lane, "release-node receipt lane exists");
  assert.equal(lane.command, "node scripts/tdd/node-lane.mjs " + [
    "check-entitlements.test.mjs", "release-workflow.test.mjs", "workflow-steps.test.mjs", "appcast.test.mjs",
  ].map((name) => `scripts/release/${name}`).join(" "));
});

/** The release job's steps as {name, text}, in order. The workflow is ours, so a line splitter is enough. */
function steps() {
  const body = workflow.slice(workflow.indexOf("\n    steps:\n"));
  const parts = body.split(/^      - name: /m).slice(1);
  return parts.map((part) => ({ name: part.split("\n")[0].trim(), text: part }));
}
const step = (pattern) => {
  const found = steps().find((entry) => pattern.test(entry.name));
  assert.ok(found, `no step named ${pattern}`);
  return found;
};
const index = (pattern) => steps().findIndex((entry) => pattern.test(entry.name));

test("only the mado-v* tag pattern triggers a release", () => {
  const on = workflow.slice(workflow.indexOf("\non:\n") + 1, workflow.indexOf("\npermissions:"));
  assert.match(on, /^on:\n  push:\n    tags:\n      - 'mado-v\*'\n  workflow_dispatch:\n    inputs:/);
  assert.match(on, /commit_sha:\n        required: true/);
  assert.match(on, /version:\n        required: true/);
  assert.doesNotMatch(on, /pull_request|pull_request_target|repository_dispatch/);
});

test("manual rehearsal uses the same signed verification steps and cannot reach release writes", () => {
  assert.equal((workflow.match(/^  release:$/gm) ?? []).length, 1, "one shared job");
  assert.match(workflow, /github\.repository == 'anzchy\/mado'/);
  assert.match(workflow, /RELEASE_MODE: \$\{\{ github\.event_name == 'workflow_dispatch' && 'rehearsal' \|\| 'tag' \}\}/);
  assert.match(step(/^Checkout$/).text, /ref: \$\{\{ github\.event_name == 'workflow_dispatch' && inputs\.commit_sha \|\| '' \}\}/);
  assert.match(step(/^Checkout$/).text, /persist-credentials: \$\{\{ github\.event_name != 'workflow_dispatch' \}\}/);
  assert.match(step(/^Check rehearsal inputs$/).text, /if: env\.RELEASE_MODE == 'rehearsal'/);
  assert.match(step(/^Check rehearsal inputs$/).text, /git cat-file -e/);
  assert.match(step(/^Check rehearsal inputs$/).text, /git for-each-ref --contains "\$REHEARSAL_SHA" refs\/remotes\/origin/);
  for (const name of [/^Build Release$/, /^Re-sign Sparkle/, /^Check entitlements/, /^Check product identity/, /^Check package contents$/]) {
    assert.doesNotMatch(step(name).text, /if:/, `shared verification: ${name}`);
  }
  for (const name of [/^Notarise the DMG$/, /^Build and sign the DMG$/, /^Write the DMG checksum$/, /^Create the draft release$/, /^Sign the update and open the appcast PR$/]) {
    assert.match(step(name).text, /if: env\.RELEASE_MODE == 'tag'/, `tag-only side effect: ${name}`);
  }
  assert.match(step(/^Notarise the app$/).text, /if: env\.RELEASE_MODE == 'tag' \|\| inputs\.notarize_app == true/);
  const write = /\bgh\s+(?:release|pr)\b|\bgit\s+(?:tag|push)\b|\bgh\s+api\b[^\n]*(?:--method\s+(?:POST|PUT|PATCH|DELETE)|-X\s+(?:POST|PUT|PATCH|DELETE))|\bappcast\.mjs\b/;
  for (const entry of steps().filter(s => write.test(s.text))) {
    assert.match(entry.text, /^        if: env\.RELEASE_MODE == 'tag'$/m, `GitHub write must be tag-only: ${entry.name}`);
  }
  assert.deepEqual(steps().map(s => s.name), [
    "Checkout", "Check rehearsal inputs", "Check the tag against the project version", "Check CI on the tag commit",
    "Check the Settings help links", "Set up Xcode", "Download Sparkle tools", "Import the Developer ID certificate", "Build Release",
    "Bundle Sparkle's licence", "Re-sign Sparkle's helpers and the app", "Check entitlements of the signed app",
    "Check product identity for release", "Check package contents", "Notarise the app", "Build and sign the DMG",
    "Notarise the DMG", "Write the DMG checksum", "Create the draft release",
    "Sign the update and open the appcast PR", "Delete the temporary keychain",
  ]);
  assert.match(step(/^Delete the temporary keychain$/).text, /if: always\(\)/);
});

test("rehearsal accepts an origin branch commit and refuses an unreferenced commit", () => {
  const dir = mkdtempSync(join(tmpdir(), "mado-rehearsal-check-"));
  const git = (...args) => execFileSync("git", ["-c", "user.name=Test", "-c", "user.email=test@example.com", ...args],
    { cwd: dir, encoding: "utf8" }).trim();
  try {
    git("init", "-q", "-b", "main");
    writeFileSync(join(dir, "project.yml"), "MARKETING_VERSION: 0.0.2\n");
    mkdirSync(join(dir, "scripts/release"), { recursive: true });
    writeFileSync(join(dir, "scripts/release/release-build.sh"), "#!/bin/bash\n");
    git("add", "project.yml", "scripts/release/release-build.sh"); git("commit", "-q", "-m", "base");
    git("switch", "-q", "-c", "scratch"); git("commit", "-q", "--allow-empty", "-m", "scratch");
    const sha = git("rev-parse", "HEAD");
    const text = step(/^Check rehearsal inputs$/).text;
    const script = text.split("\n        run: |\n")[1]?.split("\n      - name:")[0]
      ?.split("\n").map(line => line.startsWith("          ") ? line.slice(10) : line).join("\n");
    assert.ok(script, "rehearsal check script");
    const run = () => {
      const envFile = join(dir, "env"); writeFileSync(envFile, "");
      return spawnSync("/bin/bash", ["--noprofile", "--norc", "-eo", "pipefail"], {
        cwd: dir, input: script, encoding: "utf8", env: { ...process.env, GITHUB_ENV: envFile,
          REHEARSAL_SHA: sha, REHEARSAL_VERSION: "0.0.2", DEVELOPMENT_TEAM: "GRT84NAK4T" },
      });
    };
    const rejected = run();
    assert.notEqual(rejected.status, 0);
    assert.match(rejected.stdout + rejected.stderr, /commit_sha must be reachable from a branch of this repository/);
    git("update-ref", "refs/remotes/origin/scratch", sha);
    const accepted = run();
    assert.equal(accepted.status, 0, accepted.stderr);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("permissions are only contents and pull-requests write plus actions read", () => {
  const block = /\npermissions:\n((?:  .*\n)+)/.exec(workflow)?.[1];
  assert.equal(block, "  contents: write\n  pull-requests: write\n  actions: read\n");
  assert.equal((workflow.match(/permissions:/g) ?? []).length, 1);
});

test("tag CI is checked immediately after version validation and before any signing secret", () => {
  const gate = step(/^Check CI on the tag commit$/);
  assert.equal(steps().filter((s) => s.name === gate.name).length, 1);
  assert.equal(index(/^Check CI on the tag commit$/), index(/^Check the tag against the project version$/) + 1);
  assert.ok(index(/^Check CI on the tag commit$/) < index(/^Import the Developer ID certificate$/));
  for (const [position, entry] of steps().entries()) {
    if (/secrets\./.test(entry.text)) assert.ok(index(/^Check CI on the tag commit$/) < position, entry.name);
  }
  assert.match(gate.text, /GH_TOKEN: \$\{\{ github\.token \}\}/);
  assert.match(gate.text, /run: node scripts\/release\/check-tag-ci\.mjs/);
  assert.match(gate.text, /if: env\.RELEASE_MODE == 'tag'/);
  assert.doesNotMatch(gate.text, /continue-on-error|\|\|/);
});

test("both modes request every Settings help link before Xcode, signing or any secret (#889)", () => {
  const gate = step(/^Check the Settings help links$/);
  assert.equal(steps().filter((s) => s.name === gate.name).length, 1);
  assert.match(gate.text, /^        run: node scripts\/release\/check-help-links\.mjs$/m);
  assert.doesNotMatch(gate.text, /^        if:/m, "runs in rehearsal and tag mode");
  assert.doesNotMatch(gate.text, /continue-on-error|\|\||secrets\.|--root|--base/);
  assert.equal(index(/^Check the Settings help links$/), index(/^Check CI on the tag commit$/) + 1);
  for (const later of [/^Set up Xcode$/, /^Import the Developer ID certificate$/, /^Build Release$/, /^Notarise the app$/]) {
    assert.ok(index(/^Check the Settings help links$/) < index(later), String(later));
  }
  for (const [position, entry] of steps().entries()) {
    if (/secrets\./.test(entry.text)) assert.ok(index(/^Check the Settings help links$/) < position, entry.name);
  }
});

test("every action is local or pinned to a full commit SHA", () => {
  const uses = [...workflow.matchAll(/uses:\s*(\S+)/g)].map((match) => match[1]);
  assert.ok(uses.length > 0);
  for (const use of uses) assert.match(use, /^(\.\/.+|[\w.-]+\/[\w.-]+@[0-9a-f]{40})$/, use);
});

test("secrets come only from secrets.*, only through env, and never echo", () => {
  const referenced = [...workflow.matchAll(/secrets\.(\w+)/g)].map((match) => match[1]);
  assert.deepEqual([...new Set(referenced)].sort(), [...SECRETS].sort());
  for (const line of workflow.split("\n").filter((l) => l.includes("secrets."))) {
    assert.match(line, /^\s+(\w+): \$\{\{ secrets\.(\w+) \}\}$/, `secret outside an env mapping: ${line}`);
  }
  assert.doesNotMatch(workflow + notarize, /set -[a-wyz]*x|set -o xtrace|bash -x/);
  assert.match(workflow, /\$\{\{ vars\.DEVELOPMENT_TEAM \}\}/);
  for (const name of SECRETS) assert.doesNotMatch(workflow, new RegExp(`echo[^\\n]*\\$\\{?${name}`), name);
});

test("the private Sparkle key only reaches sign_update on stdin", () => {
  const sign = step(/appcast/i).text;
  assert.match(sign, /printf '%s' "\$SPARKLE_ED_PRIVATE_KEY" \| "\$SPARKLE_TOOLS\/bin\/sign_update" -p --ed-key-file - /);
  // The env mapping names it twice (`NAME: ${{ secrets.NAME }}`); the other uses are the stdin pipe and its unset.
  assert.equal((workflow.match(/SPARKLE_ED_PRIVATE_KEY/g) ?? []).length, 4, "one env mapping, one stdin pipe, one unset");
  assert.match(sign, /--ed-key-file - "\$DMG"\)\n\s*unset SPARKLE_ED_PRIVATE_KEY\n/);
});

test("the release is a draft and nothing is published or merged", () => {
  const create = step(/draft release/i).text;
  assert.match(create, /args=\(release create "\$TAG"[^\n]*--draft/);
  assert.match(create, /^\s*gh "\$\{args\[@\]\}"$/m);
  assert.match(create, /--verify-tag/);
  assert.doesNotMatch(workflow, /--draft=false|gh release edit|gh pr merge|--publish|git push[^\n]*\bmain\b/);
  const pr = step(/appcast/i).text;
  assert.match(pr, /gh pr create --base main/);
  assert.match(pr, /git push --force-with-lease="refs\/heads\/\$BRANCH:\$REMOTE" origin "HEAD:refs\/heads\/\$BRANCH"/);
  assert.match(pr, /git push origin "HEAD:refs\/heads\/\$BRANCH"/);
  for (const push of pr.split("\n").filter((line) => line.includes("git push"))) assert.match(push, /"HEAD:refs\/heads\/\$BRANCH"$/, push);
});

test("the tag must be on main and match the project's marketing version", () => {
  const check = step(/version/i);
  assert.ok(index(/version/i) < index(/build release/i));
  assert.match(check.text, /git merge-base --is-ancestor "\$GITHUB_SHA" origin\/main/);
  assert.match(check.text, /MARKETING_VERSION/);
  assert.match(check.text, /git rev-list --count "\$GITHUB_SHA"/);
  assert.match(step(/checkout/i).text, /fetch-depth: 0/);
});

test("the Release build signs with Developer ID through the shared build script (#861)", () => {
  // The flags themselves (hardened runtime, no injected entitlements, stripped, keychain, timestamp) are pinned in
  // scripts/release/release-build.test.mjs; CI's PR-time Release build runs the same script ad-hoc.
  assert.match(step(/^Build Release$/).text, /^        run: scripts\/release\/release-build\.sh build developer-id$/m);
  assert.doesNotMatch(workflow, /xcodebuild/, "the build command is defined once, in scripts/release/release-build.sh");
  assert.match(step(/certificate/i).text, /Developer ID Application/);
});

test("Sparkle's tools and licence come from the shared build script (#861)", () => {
  // The pinned 2.10.0 tarball and its SHA-256 check are pinned in scripts/release/release-build.test.mjs.
  assert.match(step(/sparkle tools/i).text, /^        run: scripts\/release\/release-build\.sh sparkle-tools$/m);
  assert.match(step(/^Bundle Sparkle's licence$/).text, /^        run: scripts\/release\/release-build\.sh licence$/m);
  assert.doesNotMatch(workflow, /latest/);
});

test("Sparkle's helpers are re-signed in the documented order, then the app, without --deep", () => {
  const sign = step(/re-sign/i).text;
  const order = ["XPCServices/Installer.xpc", "XPCServices/Downloader.xpc", "Versions/B/Autoupdate", "Versions/B/Updater.app",
    '"$SPARKLE"\n', '"$APP"\n'].map((needle) => sign.indexOf(needle));
  for (const position of order) assert.ok(position >= 0, sign);
  assert.deepEqual([...order].sort((a, b) => a - b), order);
  assert.match(sign, /--preserve-metadata=entitlements[^\n]*Downloader\.xpc/);
  for (const line of sign.split("\n").filter((l) => /codesign (-f|--force)/.test(l))) {
    assert.doesNotMatch(line, /--deep/);
    assert.match(line, /-o runtime --timestamp/);
  }
  assert.match(sign, /codesign --verify --deep --strict/);
  assert.ok(index(/licence/i) < index(/re-sign/i), "the licence is added before the final app signature");
});

test("entitlement and package checks run on the signed app before notarisation", () => {
  const notarise = index(/notarise the app/i);
  assert.ok(index(/re-sign/i) < index(/entitlements/i) && index(/entitlements/i) < notarise);
  assert.ok(index(/re-sign/i) < index(/package contents/i) && index(/package contents/i) < notarise);
  // #861: the commands live in scripts/release/release-build.sh, shared with CI's PR-time Release build.
  assert.match(step(/entitlements/i).text, /^        run: scripts\/release\/release-build\.sh check-entitlements$/m);
  assert.match(step(/product identity/i).text, /^        run: scripts\/release\/release-build\.sh check-identity$/m);
  assert.match(step(/package contents/i).text, /^        run: scripts\/release\/release-build\.sh check-package$/m);
});

test("the DMG holds the stapled app and an Applications link, and is signed", () => {
  assert.ok(index(/notarise the app/i) < index(/dmg/i));
  const dmg = step(/build and sign the dmg/i).text;
  assert.match(step(/build release/i).text, /release-build\.sh build developer-id/);
  assert.match(dmg, /DMG="\$PWD\/\.build\/release\/Mado-\$VERSION\.dmg"/);
  assert.match(dmg, /ditto "\$APP" "\$STAGE\/Mado\.app"/);
  assert.match(dmg, /-volname "Mado \$VERSION"/);
  assert.match(dmg, /ln -s \/Applications/);
  assert.match(dmg, /hdiutil create /);
  assert.match(dmg, /codesign --force --sign "\$IDENTITY" --timestamp/);
});

test("notarisation uses the Apple ID contract, waits, and fails unless Accepted", () => {
  assert.match(notarize, /xcrun notarytool submit "\$1" --apple-id "\$APPLE_ID" --password "\$APPLE_APP_SPECIFIC_PASSWORD" --team-id "\$DEVELOPMENT_TEAM" --wait/);
  assert.match(notarize, /"Accepted"/);
  assert.match(notarize, /notarytool log/);
  assert.match(notarize, /^set -euo pipefail$/m);
  const app = step(/notarise the app/i).text, dmg = step(/notarise the dmg/i).text;
  for (const text of [app, dmg]) {
    assert.match(text, /scripts\/release\/notarize\.sh/);
    assert.match(text, /xcrun stapler staple/);
    assert.match(text, /xcrun stapler validate/);
  }
  assert.match(dmg, /spctl -a -t open --context context:primary-signature -v "\$DMG"/);
  assert.match(dmg, /spctl -a -vv "\$APP"/);
});

test("the release carries the DMG, its SHA-256 and notes with the privacy statement", () => {
  const create = step(/draft release/i).text;
  assert.match(create, /"\$DMG" "\$DMG\.sha256"/);
  assert.match(create, /--notes-file/);
  assert.ok(index(/checksum/i) < index(/draft release/i));
  assert.ok(index(/draft release/i) < index(/appcast/i));
  assert.match(notes, /\{\{SHA256\}\}/);
  assert.match(notes, /collects no data/);
});

test("the temporary keychain is always deleted", () => {
  const cleanup = step(/keychain/i);
  assert.equal(index(/keychain/i), steps().length - 1, "cleanup is the last step");
  assert.match(cleanup.text, /^\s+if: always\(\)$/m);
  assert.match(cleanup.text, /security delete-keychain/);
});

test("the runbook states what merging an appcast PR does, and the rc rule", () => {
  const readme = readFileSync(new URL("docs/release/README.md", root), "utf8");
  assert.match(readme, /Merging an appcast PR offers that build to every installed copy that has update checks on/);
  assert.match(readme, /For a release candidate, close the appcast PR unless you mean a general rollout/);
});

test("the runbook documents the argv boundary for the notary and keychain passwords", () => {
  const readme = readFileSync(new URL("docs/release/README.md", root), "utf8");
  assert.match(readme, /## Credentials on the runner/);
  assert.match(readme, /app-specific password[^\n]*process arguments/);
  assert.match(readme, /single-tenant[^\n]*ephemeral|ephemeral[^\n]*single-tenant/);
  for (const name of [/import the developer id certificate/i, /notarise the app/i, /notarise the dmg/i]) {
    assert.match(step(name).text, /^\s+umask 077$/m, String(name));
  }
});

test("the runbook counts the passwords in argv and names where each secret is unset, and the workflow does it", () => {
  const readme = readFileSync(new URL("docs/release/README.md", root), "utf8");
  assert.match(readme, /Four of them, the Apple ID and three passwords, still appear as \*\*process arguments\*\*/);
  assert.doesNotMatch(readme, /Two of them/);
  const unsetLine = readme.split("\n").find((line) => /unset right after its last use/.test(line)) ?? "";
  for (const name of ["DEVELOPER_ID_P12_BASE64", "DEVELOPER_ID_P12_PASSWORD", "KEYCHAIN_PASSWORD", "APPLE_ID",
    "APPLE_APP_SPECIFIC_PASSWORD", "SPARKLE_ED_PRIVATE_KEY"]) {
    assert.ok(unsetLine.includes(`\`${name}\``), `${name} missing from: ${unsetLine}`);
    assert.match(workflow, new RegExp(`^\\s+unset( \\w+)* ${name}( |$)`, "m"), `the workflow never unsets ${name}`);
  }
});

test("the workflow never names the frozen appcast as a write or signing target", () => {
  assert.doesNotMatch(workflow, /(?<![-\w])appcast\.xml/);
  assert.match(step(/appcast/i).text, /node scripts\/release\/appcast\.mjs appcast-mado\.xml/);
  assert.match(step(/appcast/i).text, /git add appcast-mado\.xml/);
});

// #861 fix 1 (M3): a rehearsal runs the commit's own scripts/release/release-build.sh. A commit from before #861 has
// none, so the input check stops early with a clear message instead of failing later at "Download Sparkle tools".
test("a rehearsal of a commit without scripts/release/release-build.sh stops at the input check", () => {
  const dir = mkdtempSync(join(tmpdir(), "mado-rehearsal-script-"));
  const git = (...args) => execFileSync("git", ["-c", "user.name=Test", "-c", "user.email=test@example.com", ...args],
    { cwd: dir, encoding: "utf8" }).trim();
  try {
    git("init", "-q", "-b", "main");
    writeFileSync(join(dir, "project.yml"), "MARKETING_VERSION: 0.0.2\n");
    git("add", "project.yml"); git("commit", "-q", "-m", "before #861");
    const sha = git("rev-parse", "HEAD");
    git("update-ref", "refs/remotes/origin/main", sha);
    const text = step(/^Check rehearsal inputs$/).text;
    const script = text.split("\n        run: |\n")[1]?.split("\n      - name:")[0]
      ?.split("\n").map(line => line.startsWith("          ") ? line.slice(10) : line).join("\n");
    const envFile = join(dir, "env"); writeFileSync(envFile, "");
    const run = spawnSync("/bin/bash", ["--noprofile", "--norc", "-eo", "pipefail"], {
      cwd: dir, input: script, encoding: "utf8", env: { ...process.env, GITHUB_ENV: envFile,
        REHEARSAL_SHA: sha, REHEARSAL_VERSION: "0.0.2", DEVELOPMENT_TEAM: "GRT84NAK4T" },
    });
    assert.equal(run.status, 1);
    assert.match(run.stdout + run.stderr,
      /::error::commit_sha [0-9a-f]{40} has no scripts\/release\/release-build\.sh \(it predates #861\); rehearse a later commit/);
    assert.equal(readFileSync(envFile, "utf8"), "", "no VERSION or BUILD for a rejected commit");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
