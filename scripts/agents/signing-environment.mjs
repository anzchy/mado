#!/usr/bin/env node
// #910: the six signing secrets live in the `release-signing` GitHub environment (owner as required reviewer, deployment
// limited to main and release tags). This check fails when a workflow references one of them anywhere but in a job that
// declares that environment, and when a job declares the environment without using a signing secret (secret-free jobs
// such as checks and the PR-time Release build must not wait for the reviewer). It runs in the Agent tooling lane through
// signing-environment.test.mjs, so it costs no extra CI job.
//
//   node scripts/agents/signing-environment.mjs [--dir .github/workflows]
//
// Exit 0: no problems. Exit 1: problems, one line each on stderr. Exit 2: usage error or unreadable directory.
//
// No YAML dependency: the scanner reads the indentation of this repository's workflows. A job is a key one level under
// the top-level `jobs:`; its environment is its own `environment:` key (scalar, `name:` block or flow mapping), never a
// deeper key such as a step's `with: environment:`. Secret references are matched on every line, comments included, so
// the scanner errs towards failing.
//
// Fix round 1 (audit i910-r1): a line scanner cannot follow YAML anchors and aliases (`env: &x` in one job, `env: *x` in
// another copies the secret reference without repeating it), nor an expression split over lines. So any anchor, alias
// or merge key in YAML structure fails (`yaml-anchor`), and so does any `${{` that does not close on its own line
// (`unterminated-expression`), block-scalar text included, since GitHub expands expressions there too. `&` and `*` inside
// quotes, expressions, comments and block-scalar text (run scripts) are not YAML anchors and are left alone.
//
// Fix round 2 (opus confirm i910-confirm1): a block-scalar header is read on the line with quotes and comments removed
// (a comment ending in `: |` used to make the following structure lines look like run-script text); a YAML tag before
// `&` no longer hides the anchor; and a double-quoted scalar that holds a backslash escape or is left open at the end of
// its line fails (`quoted-escape`), since YAML decodes `\x7B`, `\u0024` and escaped line breaks before GitHub reads
// the value, so a secret reference could be spelt without the literal text this scanner matches.
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

export const SIGNING_ENVIRONMENT = 'release-signing';
export const SIGNING_SECRETS = Object.freeze(['APPLE_ID', 'APPLE_APP_SPECIFIC_PASSWORD', 'DEVELOPER_ID_P12_BASE64',
  'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY']);

const SECRETS_WORD = String.raw`(?<![\w.-])secrets`;
const DOT_REF = new RegExp(String.raw`${SECRETS_WORD}\s*\.\s*([A-Za-z_][\w-]*)`, 'gi');
const LITERAL_INDEX_REF = new RegExp(String.raw`${SECRETS_WORD}\s*\[\s*(['"])([^'"]*)\1\s*\]`, 'gi');
const DYNAMIC_INDEX_REF = new RegExp(String.raw`${SECRETS_WORD}\s*\[(?!\s*(['"])[^'"]*\1\s*\])`, 'i');
// Inside an expression, `secrets` not followed by `.` or `[` is the whole context (toJSON(secrets), join(secrets)…).
const WHOLE_CONTEXT_REF = new RegExp(String.raw`${SECRETS_WORD}(?![\w-])(?!\s*[.[])`, 'i');
const EXPRESSION = /\$\{\{([\s\S]*?)\}\}/g;
const KEY = /^(\s*)(?:"([^"]*)"|'([^']*)'|([^\s"'#:][^:#]*?))\s*:(?:\s+(.*))?$/;
// A block scalar header: the value right after `key:` or after sequence dashes is `|` or `>` with optional modifiers.
const BLOCK_AFTER_KEY = /:\s+[|>][0-9+-]*\s*(?:#.*)?$/;
const BLOCK_AFTER_DASH = /^(\s*(?:-\s+)*-)\s+[|>][0-9+-]*\s*(?:#.*)?$/;
// An anchor (&name) or alias (*name, also in `<<: *name`) where a YAML node starts: after indentation and dashes,
// after `key:`, or after a flow `[`, `{` or `,`. Run on structure lines with quotes, expressions and comments removed.
// An optional tag (`!!map`, `!x`) may come before the anchor.
const ANCHOR = /(?:^[\s-]*|:\s+|[[{,]\s*)(?:![^\s,[\]{}]*\s+)?[&*][^\s,[\]{}]/;
// Where a double-quoted scalar can start: the same node starts, an optional tag, then `"`.
const QUOTED_START = /(?:^[\s-]*|:\s+|[[{,]\s*)(?:![^\s,[\]{}]*\s+)?"/g;

const indentOf = (line) => line.length - line.trimStart().length;
const dashColumn = (line) => /^\s*(?:-\s+)*/.exec(line)[0].length;
const unquotedStructure = (line) => line.replace(/\$\{\{[\s\S]*?\}\}/g, ' ').replace(/'[^']*'|"(?:[^"\\]|\\.)*"/g, ' ')
  .replace(/(^|\s)#.*$/, '$1');
/** True when a `${{` on the line has no `}}` after it on the same line. */
export function hasUnterminatedExpression(line) {
  let at = line.indexOf('${{');
  while (at >= 0) {
    const close = line.indexOf('}}', at + 3);
    if (close < 0) return true;
    at = line.indexOf('${{', close + 2);
  }
  return false;
}
/** True when a double-quoted scalar on this structure line holds a backslash or does not close on the line. */
export function hasQuotedEscape(line) {
  for (const match of line.matchAll(QUOTED_START)) {
    let at = match.index + match[0].length;
    for (; at < line.length && line[at] !== '"'; at++) if (line[at] === '\\') return true;
    if (at >= line.length) return true;
  }
  return false;
}
const meaningful = (line) => line.trim() !== '' && !line.trimStart().startsWith('#');
const stripComment = (value) => value.replace(/(^|\s)#.*$/, '').trim();
const unquote = (value) => value.replace(/^(['"])(.*)\1$/, '$2');

function parseKey(line) {
  const match = KEY.exec(line);
  return match ? { key: match[2] ?? match[3] ?? match[4], value: stripComment(match[5] ?? '') } : null;
}

/** The signing secrets one line references, in SIGNING_SECRETS order. */
export function signingSecretsIn(line) {
  const names = new Set();
  for (const match of line.matchAll(DOT_REF)) names.add(match[1].toUpperCase());
  for (const match of line.matchAll(LITERAL_INDEX_REF)) names.add(match[2].trim().toUpperCase());
  const wholeContext = DYNAMIC_INDEX_REF.test(line) ||
    [...line.matchAll(EXPRESSION)].some((match) => WHOLE_CONTEXT_REF.test(match[1].replace(/(['"])[^'"]*\1/g, '')));
  return SIGNING_SECRETS.filter((name) => wholeContext || names.has(name));
}

function environmentValue(value) {
  const flow = /^\{(.*)\}$/.exec(value);
  if (!flow) return unquote(value);
  const name = /(?:^|,)\s*name\s*:\s*([^,]*)/.exec(flow[1]);
  return name ? unquote(name[1].trim()) : '';
}

/** Jobs (id, line, own environment, signing secrets referenced) and signing-secret references outside any job. */
export function scanWorkflow(text) {
  const jobs = [], outside = [], structural = [];
  let inJobs = false, jobIndent = null, job = null, envBlock = null, blockColumn = null;
  const record = (secrets, lineNo) => {
    for (const secret of secrets) {
      if (job) {
        if (!job.secrets.includes(secret)) { job.secrets.push(secret); job.secretLines[secret] = lineNo; }
      } else if (!outside.some((ref) => ref.secret === secret)) outside.push({ secret, line: lineNo });
    }
  };
  text.split(/\r?\n/).forEach((line, index) => {
    const lineNo = index + 1;
    // Block-scalar text (a run script) is not YAML structure: only secret references and expressions are read in it.
    if (blockColumn !== null && (line.trim() === '' || indentOf(line) > blockColumn)) {
      if (hasUnterminatedExpression(line)) structural.push({ line: lineNo, job: job?.id ?? null, problem: 'unterminated-expression' });
      record(signingSecretsIn(line), lineNo);
      return;
    }
    blockColumn = null;
    if (meaningful(line)) {
      const indent = indentOf(line);
      if (indent === 0) {
        inJobs = parseKey(line)?.key === 'jobs';
        jobIndent = null; job = null; envBlock = null;
      } else if (inJobs) {
        jobIndent ??= indent;
        if (indent <= jobIndent) {
          const parsed = parseKey(line);
          job = parsed ? { id: parsed.key, line: lineNo, environment: null, secrets: [], secretLines: {}, childIndent: null } : null;
          if (job) jobs.push(job);
          envBlock = null;
        } else if (job) {
          job.childIndent ??= indent;
          if (indent <= job.childIndent) {
            envBlock = null;
            const parsed = parseKey(line);
            if (parsed?.key === 'environment') {
              if (parsed.value === '') envBlock = { indent: null };
              else job.environment = environmentValue(parsed.value);
            }
          } else if (envBlock) {
            envBlock.indent ??= indent;
            const parsed = indent === envBlock.indent ? parseKey(line) : null;
            if (parsed?.key === 'name') job.environment = unquote(parsed.value);
          }
        }
      }
      const structure = unquotedStructure(line);
      const dash = BLOCK_AFTER_DASH.exec(structure);
      if (dash) blockColumn = dash[1].length - 1;
      else if (BLOCK_AFTER_KEY.test(structure)) blockColumn = dashColumn(line);
      if (ANCHOR.test(structure)) structural.push({ line: lineNo, job: inJobs ? job?.id ?? null : null, problem: 'yaml-anchor' });
      if (hasQuotedEscape(line)) structural.push({ line: lineNo, job: inJobs ? job?.id ?? null : null, problem: 'quoted-escape' });
    }
    if (hasUnterminatedExpression(line)) structural.push({ line: lineNo, job: inJobs ? job?.id ?? null : null, problem: 'unterminated-expression' });
    record(signingSecretsIn(line), lineNo);
  });
  return {
    jobs: jobs.map(({ id, line, environment, secrets, secretLines }) => ({ id, line, environment, secrets, secretLines })),
    outside,
    structural,
  };
}

/** Problems in one workflow: {file, line, job, secret, problem}, ordered by line. */
export function checkWorkflow(text, file) {
  const { jobs, outside, structural } = scanWorkflow(text);
  const problems = outside.map(({ secret, line }) => ({ file, line, job: null, secret, problem: 'secret-outside-job' }));
  for (const { line, job, problem } of structural) problems.push({ file, line, job, secret: null, problem });
  for (const job of jobs) {
    if (job.environment === SIGNING_ENVIRONMENT) {
      if (!job.secrets.length) problems.push({ file, line: job.line, job: job.id, secret: null, problem: 'environment-without-secret' });
    } else {
      for (const secret of job.secrets) {
        problems.push({ file, line: job.secretLines[secret], job: job.id, secret, problem: 'secret-without-environment' });
      }
    }
  }
  const order = (secret) => (secret === null ? -1 : SIGNING_SECRETS.indexOf(secret));
  return problems.sort((a, b) => a.line - b.line || order(a.secret) - order(b.secret));
}

/** Every .yml/.yaml workflow in a directory, in name order. */
export function checkWorkflowDir(dir) {
  const files = readdirSync(dir).filter((name) => /\.ya?ml$/.test(name)).sort();
  return { files, problems: files.flatMap((name) => checkWorkflow(readFileSync(join(dir, name), 'utf8'), name)) };
}

export function describe(problem, dir) {
  const where = `${join(dir, problem.file)}:${problem.line}`;
  if (problem.problem === 'secret-outside-job') {
    return `${where}: secrets.${problem.secret} is referenced outside any job; only a job with environment: ${SIGNING_ENVIRONMENT} may use it`;
  }
  if (problem.problem === 'yaml-anchor' || problem.problem === 'unterminated-expression' || problem.problem === 'quoted-escape') {
    const who = problem.job ? `job ${problem.job}` : 'the workflow (outside any job)';
    if (problem.problem === 'quoted-escape') {
      return `${where}: ${who} has a double-quoted string with a backslash escape or open at the end of its line; signing-secret placement cannot be checked, so write it on one line without escapes`;
    }
    return problem.problem === 'yaml-anchor'
      ? `${where}: ${who} uses a YAML anchor or alias; signing-secret placement cannot be checked through one, so write the keys out`
      : `${where}: ${who} has a \${{ expression that does not close on its line; signing-secret placement cannot be checked, so keep each expression on one line`;
  }
  if (problem.problem === 'environment-without-secret') {
    return `${where}: job ${problem.job} declares environment: ${SIGNING_ENVIRONMENT} but uses no signing secret; keep secret-free jobs out of the environment`;
  }
  return `${where}: job ${problem.job} references secrets.${problem.secret} without environment: ${SIGNING_ENVIRONMENT}`;
}

function main(argv) {
  let dir = '.github/workflows';
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--dir' && argv[i + 1]) dir = argv[++i];
    else { process.stderr.write('usage: signing-environment.mjs [--dir <workflows dir>]\n'); return 2; }
  }
  let result;
  try { result = checkWorkflowDir(dir); } catch (error) {
    process.stderr.write(`signing-environment: cannot read ${dir}: ${error.message}\n`);
    return 2;
  }
  for (const problem of result.problems) process.stderr.write(`${describe(problem, dir)}\n`);
  if (result.problems.length) return 1;
  process.stdout.write(`signing-environment: ok (${result.files.length} workflow${result.files.length === 1 ? '' : 's'})\n`);
  return 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) process.exitCode = main(process.argv.slice(2));
