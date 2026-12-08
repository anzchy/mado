#!/usr/bin/env node
import { existsSync, readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { posix } from 'node:path';
// Pre-rule trusted bases used by the local pre-push hook have no classifier. CI
// requires this file explicitly; once merged, both entry points load this copy.
let checkPRKind, predatesKindClassifier = false;
const classifierURL = new URL('./pr-kind-lint.mjs', import.meta.url);
try { ({ checkPRKind } = await import(classifierURL)); }
catch (error) {
  if (error.code !== 'ERR_MODULE_NOT_FOUND' || existsSync(fileURLToPath(classifierURL))) throw error;
  predatesKindClassifier = true;
}
if (!predatesKindClassifier && typeof checkPRKind !== 'function')
  throw Error('trusted scripts/agents/pr-kind-lint.mjs lacks export function checkPRKind');
// Issue 734: the App-inputs hash module is loaded only where the Device-Smoke rule needs it. Callers that copy this file
// without scripts/ci (test fixtures of local-pr-lint and merge-gate) keep working; where the rule applies, a missing
// module fails closed (no hash comparison, no App-input decision).
let inputsModule;
try {
  inputsModule = await import('../ci/app-inputs-hash.mjs');
} catch (error) {
  inputsModule = { error };
}
const inputsApi = name => {
  if (typeof inputsModule[name] !== 'function') {
    throw Error(`scripts/ci/app-inputs-hash.mjs unavailable: ${inputsModule.error?.message ?? `no ${name}`}`);
  }
  return inputsModule[name];
};
const isAppInput = file => inputsApi('isAppInput')(file);

const isUIFile = file => file.startsWith('App/') ||
  file.startsWith('Packages/MadoKit/Sources/MadoMacUI/');

const cells = line => line.split('|').slice(1, -1).map(value => value.trim());
const validStatus = value => /^(?:AUTO-PASS|NOT VERIFIED|PENDING\([A-Za-z0-9-]+\))$/.test(value);

function validSmoke(body) {
  const lines = body.split(/\r?\n/).filter(line => /^Device-Smoke:/.test(line));
  if (lines.length !== 1) return false;
  return /^Device-Smoke:\s*n\/a\s+—\s*\S.*$/i.test(lines[0]) ||
    /^Device-Smoke:\s*PASS\s+[0-9a-f]{7,40}\s+run=\S+(?:\s+inputs=[0-9a-f]{64})?\s+—\s+\S.*$/.test(lines[0]) ||
    /^Device-Smoke:\s*NOT VERIFIED\s+[0-9a-f]{7,40}\s+run=\S+\s+—\s+\S.*$/.test(lines[0]);
}

// Issue 734: the fields of a Device-Smoke line before its first " — " reason separator (the reason may say anything).
const smokeFields = line => line.split(/\s—\s/)[0];
const smokeInputs = line => [...smokeFields(line).matchAll(/(?:^|\s)inputs=(\S*)/g)].map(match => match[1]);

export function checkUIParity(body, files) {
  if (!files.some(isUIFile)) return { ok: true };
  const section = body.match(/^## UI-Parity\s*$([\s\S]*?)(?=^##\s|$(?![\s\S]))/m)?.[1] ?? '';
  const lines = section.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  for (let i = 0; i + 2 < lines.length; i++) {
    const header = cells(lines[i]);
    const rule = cells(lines[i + 1]);
    const row = cells(lines[i + 2]);
    if (header.length >= 2 && rule.length === header.length && row.length === header.length &&
        rule.every(value => /^:?-{3,}:?$/.test(value)) && row.every(Boolean)) {
      const status = header.findIndex(value => value.toLowerCase() === 'status');
      if (status < 0) return { ok: false, reason: 'UI-Parity table needs a Status column' };
      for (let j = i + 2; j < lines.length && lines[j].startsWith('|'); j++) {
        const values = cells(lines[j]);
        if (values.length !== header.length || !values.every(Boolean) || !validStatus(values[status]))
          return { ok: false, reason: 'UI-Parity table has an invalid or FAIL state status' };
      }
      return { ok: true };
    }
  }
  return { ok: false, reason: 'UI files changed; PR body needs a populated ## UI-Parity table' };
}

export function checkMadoVerifyEvidence(body, files, head, readComment) {
  if (!files.some(isUIFile)) return { ok: true };
  const links = [...stripFencedCodeBlocks(body).matchAll(/https:\/\/github\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)\/issues\/([1-9]\d*)#issuecomment-([1-9]\d*)(?![A-Za-z0-9-])/g)];
  if (!links.length) return { ok: false, reason: 'App-facing change needs a mado-verify issue comment link' };
  let lookupFailed = false, sawMarker = false;
  for (const link of links) {
    try {
      const comment = readComment(link[0]);
      const text = typeof comment === 'string' ? comment : comment?.body;
      if (typeof text !== 'string') throw Error('missing comment body');
      const marker = /^<!-- mado-verify issue=([1-9]\d*) task=[A-Za-z0-9-]+ head=([0-9a-f]{40}) -->$/gm;
      for (const found of text.matchAll(marker)) {
        if (found[1] !== link[3]) continue;
        sawMarker = true;
        if (found[2].toLowerCase() === head.toLowerCase()) return { ok: true };
      }
    } catch {
      lookupFailed = true;
    }
  }
  if (lookupFailed) return { ok: false, reason: 'mado-verify issue comment lookup failed, retry' };
  return { ok: false, reason: sawMarker ? 'mado-verify evidence head does not match PR head' :
    'mado-verify issue comment lacks the head marker' };
}

const gateLanes = ['package-tests', 'package-coverage', 'app-tests', 'unsigned-build', 'node-tooling', 'ledger', 'diff-check', 'design-check', 'audit', 'device-smoke'];
const gateStatuses = new Set(['PASS', 'FAIL', 'NOT RUN', 'N/A', 'NOT VERIFIED']);

const codeInputs = ['App/', 'AppTests/', 'Packages/', 'UITests/', 'project.yml',
  'TestAssets/', 'design/', 'scripts/perf/fixtures/', 'THIRD_PARTY_NOTICES.md',
  '.github/workflows/ci.yml', '.github/actions/', 'scripts/ci/', 'scripts/tdd/', 'scripts/heavy-lock.sh'];
const ledgerInputs = ['docs/feature-ledger.md', 'docs/feature-ledger.html', 'scripts/ledger/',
  'package.json', '.github/workflows/ci.yml'];
// Conservative input supersets of the jobs in ci.yml and pr-body.yml. Null means
// file equality alone cannot reliably establish that lane's evidence is current.
const gateInputs = {
  'package-tests': codeInputs,
  'package-macui-tests': codeInputs,
  'app-tests': codeInputs,
  // These also depend on the generated-ledger check, which Walking skeleton requires (now its own Ledger HTML check job).
  'unsigned-build': [...codeInputs, ...ledgerInputs],
  'walking-skeleton': [...codeInputs, ...ledgerInputs],
  // Agent/perf tests read documents, templates and repository references too.
  'node-tooling': ['.'],
  ledger: ledgerInputs,
  'design-check': ['App/', 'Packages/', 'design/', 'scripts/', 'package.json', 'package-lock.json', '.github/workflows/ci.yml'],
  // Swift coverage also reads its runner, LCOV exporter/aggregator and gate config.
  'package-coverage': [...codeInputs, '.agents/skills/mado-delegator/scripts/', '.claude/tdd-guardian/config.json'],
  'diff-check': null,
  audit: null,
  'device-smoke': null,
  gardener: null,
};

function ancestorInputsChanged(git, lane, sha, head) {
  const inputs = Object.hasOwn(gateInputs, lane) ? gateInputs[lane] : null;
  if (!inputs || !git) return undefined;
  try {
    if (git.isAncestor(sha, head) === true) return git.inputsChanged(sha, head, inputs);
  } catch {
    // An unavailable revision or failed git operation proves neither equality nor change.
  }
  return undefined;
}

function stripFencedCodeBlocks(body) {
  const lines = [];
  let fence;
  for (const line of body.split(/\r?\n/)) {
    if (fence) {
      const closing = line.match(/^ {0,3}(`{3,}|~{3,})\s*$/);
      if (closing && closing[1][0] === fence[0] && closing[1].length >= fence.length) fence = undefined;
      continue;
    }
    const opening = line.match(/^ {0,3}(`{3,}|~{3,})/);
    if (opening) fence = opening[1];
    else lines.push(line);
  }
  return lines.join('\n');
}

// Match pre-push checker_changed pathspecs, including an exact-path replacement.
// Kept here because the trusted hook is standalone shell; sharing would change
// its execution/dependency boundary rather than just its deferral messages.
const checkerPaths = { ledger: 'scripts/ledger', design: 'scripts/design' };

// Syntax/identity checks catch mistaken citations; reviewers establish existence,
// independence and coverage. Fragments never make one report into two reports.
function auditReferenceIdentity(ref) {
  // After the anzchy/picsee -> anzchy/mado rename (#554) both spellings name one report.
  const review = /^https:\/\/github\.com\/anzchy\/(?:picsee|mado)(\/pull\/[1-9]\d*#(?:pullrequestreview|issuecomment)-[1-9]\d*)$/.exec(ref);
  if (review) return `https://github.com/anzchy/mado${review[1]}`;
  if (!ref.startsWith('~/.mado/herdr/') || /\s/.test(ref)) return undefined;
  const [path, fragment, ...extra] = ref.split('#');
  if (extra.length || (fragment !== undefined && !/^[\w-]+$/.test(fragment))) return undefined;
  const normalized = posix.normalize(path);
  if (/(?:^|[./_-])(?:tbd|none|todo|x|n[/-]a)(?=$|[./_-])/i.test(normalized)) return undefined;
  if (!/^~\/\.mado\/herdr\/[a-z0-9]+(?:-[a-z0-9]+)*-auditor\/[A-Za-z0-9][A-Za-z0-9._-]*-(?:audit|confirm)[A-Za-z0-9._-]*\.md$/.test(normalized)) return undefined;
  return normalized;
}

function checkCheckerChange(body, files, head) {
  const changed = Object.entries(checkerPaths)
    .filter(([, path]) => files.some(file => file === path || file.startsWith(path + '/')))
    .map(([family]) => family);
  // A stray acknowledgement is harmless on a PR outside these checker families.
  if (changed.length === 0) return { ok: true };
  const lines = stripFencedCodeBlocks(body).replace(/<!--[\s\S]*?(?:-->|$)/g, '')
    .split(/\r?\n/).filter(line => /^Checker-Change:/.test(line));
  const fail = reason => ({ ok: false, reason: `Checker-Change: ${reason}` });
  if (lines.length === 0) return fail(`required for changed checker families: ${changed.join(',')}`);
  if (lines.length !== 1) return fail('exactly one acknowledgement line is required');
  const match = lines[0].match(/^Checker-Change:[ \t]+([0-9a-f]{40})[ \t]+families=([a-z,]+)[ \t]+—[ \t]+([^\r\n]*?)[ \t]+—[ \t]+audits:[ \t]*([^\r\n]*)$/i);
  if (!match) return fail('invalid format; expected <40-hex head SHA> families=ledger,design — <rationale> — audits: <ref>,<ref>');
  const [, sha, listed, rationale, audits] = match;
  if (sha.toLowerCase() !== head.toLowerCase()) return fail('head SHA must equal the full current PR head SHA');
  const families = listed.split(',');
  if (families.some(family => !Object.hasOwn(checkerPaths, family)) || new Set(families).size !== families.length)
    return fail('families must be unique known names: ledger,design');
  const missing = changed.filter(family => !families.includes(family));
  if (missing.length) return fail(`missing changed checker families: ${missing.join(',')}`);
  if (!rationale.replace(/[\s—–-]/g, '')) return fail('a nonempty rationale beyond separators is required');
  const refs = audits.split(',').map(ref => auditReferenceIdentity(ref.trim()));
  if (refs.length < 2 || refs.some(ref => ref === undefined) || new Set(refs).size !== refs.length)
    return fail('audits need at least two distinct normalized herdr auditor report paths or anzchy/picsee or anzchy/mado PR review/comment URLs; no placeholders; reviewers verify independence and coverage');
  return { ok: true };
}

export function checkGates(body, head, git) {
  const unfencedBody = stripFencedCodeBlocks(body);
  const headings = unfencedBody.match(/^#{1,6}\s+gates\b.*$/gmi) ?? [];
  const setextHeadings = [...unfencedBody.matchAll(/^([^\r\n]+)\r?\n[ \t]*(?:=+|-+)[ \t]*$/gmi)]
    .map(match => match[1].trim())
    .filter(heading => /^gates\b/i.test(heading));
  headings.push(...setextHeadings);
  if (headings.length === 0) return { ok: false, reason: 'missing ## Gates table' };
  const ambiguous = headings.find(heading => heading.trimEnd() !== '## Gates');
  if (ambiguous) return { ok: false, reason: `ambiguous Gates heading: ${ambiguous}` };
  if (headings.length > 1) return { ok: false, reason: 'duplicate ## Gates section' };
  const section = unfencedBody.match(/^## Gates\s*$([\s\S]*?)(?=^##\s|^[^\r\n]+\r?\n[ \t]*(?:=+|-+)[ \t]*$|$(?![\s\S]))/m)[1];
  const lines = section.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  let headerAt = -1;
  for (let i = 0; i + 2 < lines.length; i++) {
    const header = cells(lines[i]);
    const rule = cells(lines[i + 1]);
    if (header.length === 4 && header.every((value, index) => value === ['Lane', 'Status', 'SHA', 'Source'][index]) &&
        rule.length === 4 && rule.every(value => /^:?-{3,}:?$/.test(value))) {
      headerAt = i;
      break;
    }
  }
  if (headerAt < 0) return { ok: false, reason: 'missing ## Gates table' };

  const rows = [];
  const seen = new Set();
  let tableEnd = headerAt + 2;
  for (; tableEnd < lines.length && lines[tableEnd].startsWith('|'); tableEnd++) {
    const values = cells(lines[tableEnd]);
    if (values.length !== 4 || !values[0]) return { ok: false, reason: 'invalid ## Gates table row' };
    rows.push(values);
    const lane = values[0].toLowerCase();
    if (seen.has(lane)) return { ok: false, reason: `duplicate ${lane} lane` };
    seen.add(lane);
  }
  for (let i = 0; i < lines.length; i++) {
    if ((i < headerAt || i >= tableEnd) && /^\|.*\|$/.test(lines[i])) {
      return { ok: false, reason: 'unconsumed Gates row after the authoritative table' };
    }
  }
  for (const lane of gateLanes) {
    if (!seen.has(lane)) return { ok: false, reason: `missing ${lane} lane` };
  }

  const smokeLines = unfencedBody.split(/\r?\n/).filter(line => /^Device-Smoke:/.test(line));
  // A PASS line with inputs= is current when its App-inputs hash equals the PR head's (checked below, fail closed), not
  // when its SHA is the head: the smoke verdict follows the App build inputs (issue 734).
  const smokeFollowsInputs = smokeLines.length === 1 && smokeInputs(smokeLines[0]).length > 0;
  for (const [printedLane, status, sha, source] of rows) {
    const lane = printedLane.toLowerCase();
    if (!gateStatuses.has(status)) return { ok: false, reason: `${lane} has invalid status ${status}` };
    if (status === 'PASS' || status === 'FAIL' || status === 'NOT VERIFIED') {
      if (!/^[0-9a-f]{7,40}$/i.test(sha)) return { ok: false, reason: `${lane} ${status} needs a 7-40 hex SHA` };
      if (!source) return { ok: false, reason: `${lane} ${status} needs a Source` };
    } else {
      if (sha !== '' && sha !== '—') return { ok: false, reason: `${lane} ${status} needs an empty or — SHA` };
      if (!source || source === '-' || source === '—') return { ok: false, reason: `${lane} ${status} needs a Source reason` };
    }
    if (status === 'FAIL') return { ok: false, reason: `${lane} is a FAIL row` };
    if (status === 'PASS' && !head.toLowerCase().startsWith(sha.toLowerCase()) &&
        !(lane === 'device-smoke' && smokeFollowsInputs)) {
      const changed = ancestorInputsChanged(git, lane, sha, head);
      if (changed === true && /\bCODE same [0-9a-f]{40}\b/.test(source)) {
        return { ok: false, reason: `${lane} PASS has a stale head: inputs changed since ${sha}` };
      }
      if (changed === true || (changed !== false && !/\bCODE same [0-9a-f]{40}\b/.test(source))) {
        return { ok: false, reason: `${lane} PASS has a stale head without CODE same evidence` };
      }
    }
  }

  if (smokeLines.length > 0) {
    if (smokeLines.length !== 1) return { ok: false, reason: 'Device-Smoke lines must be unique and agree with the device-smoke row' };
    const smoke = smokeLines[0].match(/^Device-Smoke:\s*(PASS|NOT VERIFIED|n\/a)(?:\s+([0-9a-f]{7,40}))?\b/i);
    const deviceRow = rows.find(values => values[0].toLowerCase() === 'device-smoke');
    if (!smoke) return { ok: false, reason: 'Device-Smoke line does not agree with the device-smoke row' };
    const smokeStatus = smoke[1].toLowerCase() === 'n/a' ? 'N/A' : smoke[1].toUpperCase();
    if (deviceRow[1] !== smokeStatus) return { ok: false, reason: 'Device-Smoke status does not agree with the device-smoke row' };
    if (smokeStatus !== 'N/A' && (!smoke[2] || smoke[2].toLowerCase() !== deviceRow[2].toLowerCase())) {
      return { ok: false, reason: 'Device-Smoke SHA does not equal the device-smoke row SHA' };
    }
    const claimed = smokeInputs(smokeLines[0]);
    if (claimed.length) {
      if (smokeStatus !== 'PASS') return { ok: false, reason: 'inputs= belongs on a Device-Smoke PASS line' };
      if (claimed.length !== 1 || !/^[0-9a-f]{64}$/.test(claimed[0])) {
        return { ok: false, reason: 'Device-Smoke inputs= needs one 64-hex App-inputs hash (scripts/ci/app-inputs-hash.mjs)' };
      }
      let current, detail = '';
      try {
        current = git?.appInputsHash?.(head);
      } catch (error) {
        detail = `: ${error?.message ?? error}`;
      }
      if (typeof current !== 'string' || !/^[0-9a-f]{64}$/.test(current)) {
        return { ok: false, reason: `Device-Smoke inputs= could not be compared: App-inputs hash of the PR head not computed${detail}` };
      }
      if (current !== claimed[0]) {
        return { ok: false, reason: `Device-Smoke inputs=${claimed[0]} differs from the PR head App inputs ${current}; redo the smoke for the changed paths` };
      }
      // Audit F1: the claim is bound to the smoked commit. A smoke at the head is already covered by the check above;
      // any other SHA must resolve in this clone and hash to the claim, so an old smoke cannot borrow the head's hash.
      const smokedSha = smoke[2];
      if (!head.toLowerCase().startsWith(smokedSha.toLowerCase())) {
        let smoked, smokedDetail = '';
        try {
          smoked = git?.appInputsHash?.(smokedSha);
        } catch (error) {
          smokedDetail = `: ${error?.message ?? error}`;
        }
        if (typeof smoked !== 'string' || !/^[0-9a-f]{64}$/.test(smoked)) {
          return { ok: false, reason: `Device-Smoke ${smokedSha}: App-inputs hash of the smoked commit not computed; fetch that commit or deepen the clone (fetch-depth: 0) and retry${smokedDetail}` };
        }
        if (smoked !== claimed[0]) {
          return { ok: false, reason: `Device-Smoke inputs=${claimed[0]} is not the App-inputs hash of the smoked commit ${smokedSha} (${smoked}); redo the smoke` };
        }
      }
    }
  }
  return { ok: true };
}

// Issue 734 transition rule: on a PR that changes an App build input (isAppInput, the same lists the hash covers), a
// Device-Smoke PASS must carry inputs=<hash>; the head-SHA-only PASS form stays accepted only for tooling-only PRs. n/a and
// NOT VERIFIED lines are unchanged. Format and agreement with the Gates row are checked by validSmoke and checkGates.
export function checkSmokeInputs(body, files) {
  const lines = stripFencedCodeBlocks(body).split(/\r?\n/).filter(line => /^Device-Smoke:/.test(line));
  if (lines.length !== 1 || !/^Device-Smoke:\s*PASS\b/i.test(lines[0]) || smokeInputs(lines[0]).length) return { ok: true };
  if (!files.some(isAppInput)) return { ok: true };
  return { ok: false, reason: 'App inputs changed; Device-Smoke PASS needs inputs=<hash> from scripts/ci/app-inputs-hash.mjs (the head-SHA form is only for tooling-only PRs)' };
}

// #1016: pure PR-body rule; the CLI supplies the changed files, App diff and catalog.
export function checkJourneySync(body, files, diff, beforeStrings, afterStrings, manifest, journeys) {
  const stringsPath = 'App/Resources/Localizable.xcstrings';
  const viewPath = file => (file.startsWith('App/') || file.startsWith('Packages/MadoKit/Sources/MadoMacUI/')) &&
    /^(?:.*View|.*Controller|.*Menu.*|.*Toolbar.*|.*Window.*)\.swift$/.test(file.split('/').at(-1));
  const token = /(?:Button\(|Menu\(|NSMenuItem|Text\(|\.help\(|\.accessibilityLabel\(|CommandGroup|\.frame\(width:)/;
  const triggers = new Set(files.filter(file => file === stringsPath || viewPath(file)));
  // Git C-quotes unusual patch headers and appends a tab after paths with spaces.
  // The -z name list and patch come from the same no-renames diff, in file order.
  const appFiles = files.filter(file => file.startsWith('App/'));
  let patchIndex = -1;
  let path;
  for (const line of diff.split(/\r?\n/)) {
    if (line.startsWith('diff --git ')) path = appFiles[++patchIndex];
    else if (line.startsWith('+++ /dev/null')) path = undefined;
    else if (path?.startsWith('App/') && path.endsWith('.swift') &&
             line.startsWith('+') && !line.startsWith('+++') && token.test(line.slice(1))) triggers.add(path);
  }
  if (!triggers.size) return {ok: true};

  const oldKeys = beforeStrings?.strings ?? {};
  const newKeys = afterStrings?.strings ?? {};
  const changedKeys = files.includes(stringsPath) ? Object.entries(newKeys)
    .filter(([key, value]) => value?.shouldTranslate !== false && JSON.stringify(value) !== JSON.stringify(oldKeys[key]))
    .map(([key]) => key) : [];
  const context = `triggered by: ${[...triggers].join(', ')}${changedKeys.length ? `; user-facing keys: ${changedKeys.join(', ')}` : ''}`;
  const examples = 'Use exactly one line: Journey-Sync: updated J5, states/capture-bar.html — <one-line change> (and change states/journeys.html or states/*.html); or Journey-Sync: n/a (internal-refactor|bugfix-no-flow-change|minor-layout-tweak|unused-or-debug-string) — <explanation of at least 20 characters>.';
  const fail = message => ({ok: false, reason: `Journey-Sync: ${message}; ${context}. ${examples}`});
  const catalogError = beforeStrings?.catalogError || afterStrings?.catalogError || manifest?.catalogError;
  if (catalogError) return fail(catalogError);
  const lines = stripFencedCodeBlocks(body).split(/\r?\n/).filter(line => line.startsWith('Journey-Sync:'));
  if (lines.length !== 1) return fail('exactly one declaration line required');
  // Scan each separator once. Overlapping whitespace regex groups on an untrusted
  // PR body can backtrack for minutes on a long line without a separator.
  const splitExplanation = value => {
    let best;
    for (const dash of ['—', '–', '-']) {
      for (let at = value.indexOf(dash); at !== -1; at = value.indexOf(dash, at + 1)) {
        if (at > 0 && at + 1 < value.length && /[ \t]/.test(value[at - 1]) && /[ \t]/.test(value[at + 1]) &&
            (best === undefined || at < best)) best = at;
      }
    }
    return best === undefined ? undefined : [value.slice(0, best).trim(), value.slice(best + 1).trim()];
  };
  const updatedPrefix = /^Journey-Sync: updated[ \t]+/.exec(lines[0]);
  if (updatedPrefix) {
    const parts = splitExplanation(lines[0].slice(updatedPrefix[0].length));
    if (!parts || !parts[1]) return fail('updated needs a nonblank one-line explanation');
    const ids = parts[0].split(',').map(id => id.trim());
    const stateFiles = new Set((manifest?.states ?? []).map(state => `states/${state.file}`));
    const journeyIDs = new Set([...journeys.matchAll(/\bid:\s*['"](J\d+)['"]/g)].map(match => match[1]));
    if (!ids.length || ids.some(id => !journeyIDs.has(id) && !stateFiles.has(id))) return fail('updated names an unknown or empty journey/state ID');
    if (!files.some(file => /^design\/prototypes\/picsee-browser\/states\/(?:journeys|[^/]+)\.html$/.test(file)))
      return fail('updated requires a changed states/journeys.html or states/*.html file');
    return {ok: true};
  }
  const na = /^Journey-Sync: n\/a \(([^)]+)\)/.exec(lines[0]);
  const explanation = na && splitExplanation(lines[0].slice(na[0].length));
  if (!na || !explanation || explanation[0]) return fail('invalid declaration format');
  if (!['internal-refactor', 'bugfix-no-flow-change', 'minor-layout-tweak', 'unused-or-debug-string'].includes(na[1]))
    return fail('unknown n/a reason code');
  if (explanation[1].length < 20) return fail('n/a explanation must be at least 20 characters');
  if (changedKeys.length) return fail('n/a cannot cover changed user-facing xcstrings keys');
  return {ok: true};
}

// Only the CLI touches git; checkGates receives evidence through this boundary.
function gitAdapter() {
  const cwd = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
  const options = { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] };
  const resolve = sha => {
    // Match object IDs uniquely, without peeling annotated tags into commits.
    const matches = execFileSync('git', ['rev-parse', `--disambiguate=${sha.toLowerCase()}`], options).trim().split('\n');
    if (matches.length !== 1 || !matches[0] ||
        execFileSync('git', ['cat-file', '-t', matches[0]], options).trim() !== 'commit') {
      throw Error('SHA must uniquely name a commit object');
    }
    return matches[0];
  };
  const quiet = args => {
    try {
      execFileSync('git', args, options);
      return 0;
    } catch (error) {
      if (error.status === 1) return 1;
      throw error;
    }
  };
  return {
    isAncestor: (sha, head) => quiet(['merge-base', '--is-ancestor', resolve(sha), resolve(head)]) === 0,
    inputsChanged: (sha, head, inputs) => quiet(['diff', '--quiet', resolve(sha), resolve(head), '--', ...inputs]) === 1,
    // Issue 734 boundary: the committed App-inputs hash of a commit (the PR head or the smoked SHA), resolved as a
    // unique commit object like the other evidence SHAs; throws when it cannot be computed.
    appInputsHash: rev => inputsApi('appInputsHash')({ cwd, rev: resolve(rev) }).hash,
  };
}

function commentAdapter(url) {
  const link = /^https:\/\/github\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)\/issues\/([1-9]\d*)#issuecomment-([1-9]\d*)$/.exec(url);
  if (!link) throw Error('invalid issue comment link');
  const output = execFileSync('gh', ['api', `repos/${link[1]}/${link[2]}/issues/comments/${link[4]}`],
    {encoding:'utf8', stdio:['ignore','pipe','pipe'], timeout:10000});
  return JSON.parse(output);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const args = process.argv.slice(2);
  const bodyAt = args.indexOf('--body-file');
  const baseAt = args.indexOf('--base');
  const expectAt = args.indexOf('--expect');
  if (bodyAt < 0 || !args[bodyAt + 1] || baseAt < 0 || !args[baseAt + 1] ||
      !/^[A-Za-z0-9._/-]+$/.test(args[baseAt + 1]) || args[baseAt + 1].includes('..') ||
      (expectAt >= 0 && !/^[0-9a-f]{40}$/i.test(args[expectAt + 1] ?? ''))) {
    console.error('usage: node scripts/agents/ui-parity-pr-body-lint.mjs --base main --body-file /path/to/body.md [--expect <40-hex head>]');
    process.exitCode = 2;
  } else {
    try {
      const root = execFileSync('git', ['rev-parse', '--show-toplevel'], {encoding: 'utf8'}).trim();
      const git = args => execFileSync('git', args, {cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
      const head = git(['rev-parse', 'HEAD']).trim();
      const base = git(['merge-base', args[baseAt + 1], head]).trim();
      const files = git(['diff', '--no-renames', '--name-only', '-z', '--diff-filter=ACMRDT', `${base}..${head}`]).split('\0').filter(Boolean);
      const kindFiles = git(['diff', '--name-only', '-z', '--diff-filter=ACMRDT', `${base}..${head}`]).split('\0').filter(Boolean);
      const body = readFileSync(args[bodyAt + 1], 'utf8');
      const commits = git(['log', '--format=%H%x00%B%x00', `${base}..${head}`]).split('\0').reduce((all, value, index, parts) => {
        if (index % 2 === 0 && value.trim()) all.push({sha:value.trim(), message:parts[index + 1] ?? ''});
        return all;
      }, []);
      const ledgerDiff = files.includes('docs/feature-ledger.md') ? git(['diff', '--no-ext-diff', '--no-renames', '-U0', `${base}..${head}`, '--', 'docs/feature-ledger.md']) : '';
      const records = Object.fromEntries(kindFiles.filter(path => path.startsWith('docs/validation/')).flatMap(path => {
        try { return [[path, git(['show', `${head}:${path}`])]]; }
        catch (error) { if (error.status === 128) return []; throw error; }
      }));
      const containsCommit = (source, target) => {
        try {
          if (git(['cat-file', '-t', source]).trim() !== 'commit' || git(['cat-file', '-t', target]).trim() !== 'commit') return false;
          git(['merge-base', '--is-ancestor', source, target]); return true;
        }
        catch { return false; }
      };
      const appDiff = execFileSync('git', ['diff', '--no-ext-diff', '--no-renames', '-U0', `${base}..${head}`, '--', 'App/'],
        {cwd: root, encoding: 'utf8', maxBuffer: 32 * 1024 * 1024});
      const atRevision = (rev, path) => {
        try { return git(['show', `${rev}:${path}`]); }
        catch (error) { if (error.status === 128) return null; throw error; }
      };
      const jsonAtRevision = (rev, path, fallback) => {
        const source = atRevision(rev, path);
        if (source === null) return fallback;
        try { return JSON.parse(source); }
        catch { return {catalogError: `malformed ${path} in ${rev === head ? 'HEAD' : 'base'}`}; }
      };
      const stringsPath = 'App/Resources/Localizable.xcstrings';
      let beforeStrings = {}, afterStrings = {};
      if (files.includes(stringsPath)) {
        beforeStrings = jsonAtRevision(base, stringsPath, {strings:{}});
        afterStrings = jsonAtRevision(head, stringsPath, {strings:{}});
      }
      const manifest = jsonAtRevision(head, 'design/prototypes/picsee-browser/states/manifest.json', {states:[]});
      const journeys = atRevision(head, 'design/prototypes/picsee-browser/states/journeys.html') ?? '';
      let result = checkJourneySync(body, files, appDiff, beforeStrings, afterStrings, manifest, journeys);
      if (result.ok) result = checkUIParity(body, files);
      if (result.ok && (files.some(isUIFile) || /^Device-Smoke:/m.test(body)) && !validSmoke(body)) {
        result.ok = false;
        result.reason = 'UI files changed; PR body needs a Device-Smoke: line for the changed path';
      }
      if (result.ok) result = checkSmokeInputs(body, files);
      if (result.ok) {
        if (expectAt >= 0 && args[expectAt + 1].toLowerCase() !== head.toLowerCase()) {
          result = {ok:false, reason:'--expect does not match current PR head'};
        } else {
          result = checkGates(body, head, gitAdapter());
          if (result.ok) result = checkCheckerChange(body, files, head);
          if (result.ok) result = checkMadoVerifyEvidence(body, files, head, commentAdapter);
          if (predatesKindClassifier) console.log('pr-kind-lint: trusted base predates the classifier; kind check skipped for this migration PR');
          if (result.ok && checkPRKind) result = checkPRKind({paths:kindFiles, commits, ledgerDiff, records, containsCommit, base});
        }
      }
      if (!result.ok) { console.error(result.reason); process.exitCode = 1; }
      else console.log('UI-Parity PR body: PASS');
    } catch (error) {
      console.error(error.message);
      process.exitCode = 2;
    }
  }
}
