#!/usr/bin/env node
// Release gate for #889: every help-site page the app links to must answer 200 before a release is signed.
// The list comes from the app sources, not a hand-kept copy: each `URL(string: "<base>page")` literal in a Swift
// file is one link. A help-site address written any other way is an error, so a new link cannot slip past the check.
//
// Scanned set (SCAN_ROOTS): every file under App/ and Packages/, and project.yml, except the binary formats in
// SKIPPED_EXTENSIONS, Packages/<package>/Tests/ and files or folders whose name starts with a dot (.build, .swiftpm).
// A symbolic link in the scanned set is an error: the check does not follow links. Links count only in Swift
// files; a help-site address in any other scanned file (Localizable.xcstrings, Info.plist, project.yml, ...) is an
// error. The tests check that every path project.yml ships lies inside this set.
//
// Fail closed against computed addresses (#889 fix 1). String literals joined by `+` count as one, across lines.
// - A piece of the help-site host (the host, or two adjacent labels such as `anzchy.github` or `github.io`, in any
//   letter case) anywhere outside a link literal is an error, in a literal or not.
// - In Swift, a literal that ends with the start of the host or begins with its end (4 characters or more:
//   `"https://anzchy.git"`, `"anzchy"`, `"hub.io/mado/..."`) is an error, so are `.appending`, `.joined()` and
//   array splits.
// - In Swift, a web-address literal whose host is computed or incomplete is an error: an interpolated, empty or
//   format (`%@`) host, a host without a dot or ending in one, or a bare host continued by `+`.
// - A link literal followed by a method call (`URL(string: "<link>")!.appendingPathComponent(...)`) is an error.
// No static scan proves a runtime-built string; these rules reject the ways a help link can be split in source.
//
// Redirects are followed only on the same origin and under the base path; a redirect elsewhere fails. The check
// tests the status only, not which page answers. It sends one GET per page with no retry: a transient Pages or
// network error fails the run; re-run it.
import { lstatSync, readdirSync, readFileSync, statSync } from "node:fs";
import { basename, extname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const HELP_SITE_BASE = "https://anzchy.github.io/mado/";
export const SCAN_ROOTS = ["App", "Packages", "project.yml"];
export const SKIPPED_EXTENSIONS = [".png", ".jpg", ".jpeg", ".gif", ".heic", ".icns", ".pdf", ".tiff", ".car"];
const SKIPPED_FOLDER = /^Packages\/[^/]+\/Tests$/;
const MAX_REDIRECTS = 5;
const TIMEOUT_MS = 20000;
const EDGE = 4;

const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const stringLiteral = /"((?:[^"\\\n]|\\.)*)"/g;
const literalChain = /"(?:[^"\\\n]|\\.)*"(?:\s*\+\s*"(?:[^"\\\n]|\\.)*")*/g;

/** The host pieces a split address would still contain: the host and each pair of adjacent labels. */
function hostPieces(hostname) {
  const labels = hostname.split(".");
  const pairs = labels.slice(1).map((label, index) => `${labels[index]}.${label}`);
  return new RegExp([labels.join("."), ...pairs].map(escape).join("|"), "i");
}

/** Whether `text` ends with the start of `hostname` or begins with its end (EDGE characters or more). */
function hostEdge(text, hostname) {
  const lower = text.toLowerCase(), host = hostname.toLowerCase();
  for (let size = EDGE; size < host.length; size++) {
    if (lower.endsWith(host.slice(0, size)) || lower.startsWith(host.slice(-size))) return true;
  }
  return false;
}

/** Why the web-address literal `text` (followed in the source by `following`) has a computed host, or null. */
function computedHost(text, following) {
  const rest = /^https?:\/\/(.*)$/is.exec(text)?.[1];
  if (rest === undefined) return null;
  const host = /^[^/?#:\\]*/.exec(rest)[0];
  const after = rest.slice(host.length);
  if (host === "" || after.startsWith("\\") || host.includes("%")) return `"${text}" has a computed host`;
  if (/^[A-Za-z0-9.-]+$/.test(host) && (!host.includes(".") || host.endsWith("."))) return `"${text}" has an incomplete host`;
  if (after === "" && /^\s*\+/.test(following)) return `"${text}" is continued by +`;
  return null;
}

/**
 * The help-site links in `sources` ({path, text, symlink?}[]), in source order, and an error for every other mention
 * of the help site's host or of a piece of it (another scheme, letter case, a computed path, a split or assembled
 * host, interpolation, a bare string, a method call on a link, any mention in a non-Swift file, a symbolic link).
 */
export function helpLinksIn(sources, base = HELP_SITE_BASE) {
  const { host, hostname } = new URL(base);
  const literal = new RegExp(`URL\\(string: "(${escape(base)}[A-Za-z0-9._~/-]+)"\\)`, "g");
  const pieces = hostPieces(hostname);
  const links = [], errors = [];
  for (const { path, text, symlink } of sources) {
    if (symlink) {
      errors.push(`${path}: a symbolic link in the scanned set; the check does not follow links, so put the file itself there`);
      continue;
    }
    const swift = path.endsWith(".swift");
    const flagged = new Map();
    const flag = (line, message) => { if (!flagged.has(line)) flagged.set(line, `${path}:${line}: ${message}`); };
    const pieceMessage = swift
      ? `${host} (or a piece of it) appears outside a URL(string: "${base}<page>") literal; write each help link as one`
      : `${host} (or a piece of it) appears in a non-Swift file; help links belong in Swift as URL(string: "${base}<page>") literals`;
    const starts = [0];
    for (let i = text.indexOf("\n"); i !== -1; i = text.indexOf("\n", i + 1)) starts.push(i + 1);
    const lineAt = (offset) => { let line = 0; while (line + 1 < starts.length && starts[line + 1] <= offset) line++; return line + 1; };

    const linkQuotes = new Set();
    if (swift) {
      for (const match of text.matchAll(literal)) {
        const line = lineAt(match.index);
        links.push({ url: match[1], path, line });
        linkQuotes.add(match.index + "URL(string: ".length);
        if (/^[!?]?\s*\./.test(text.slice(match.index + match[0].length))) {
          flag(line, `the help link is changed by a method call after its literal; link each page as one URL(string: "${base}<page>")`);
        }
      }
      for (const match of text.matchAll(literalChain)) {
        const parts = [...match[0].matchAll(stringLiteral)].map((part) => part[1]);
        if (parts.length === 1 && linkQuotes.has(match.index)) continue;
        const joined = parts.join(""), line = lineAt(match.index);
        if (pieces.test(joined)) flag(line, pieceMessage);
        else if (hostEdge(joined, hostname)) flag(line, `"${joined}" holds the start or the end of ${hostname}; write each help link as one literal`);
        else {
          const computed = computedHost(joined, text.slice(match.index + match[0].length));
          if (computed) flag(line, `${computed}; write every web address as one complete literal`);
        }
      }
    }
    text.split("\n").forEach((line, index) => {
      if (pieces.test(swift ? line.replace(stringLiteral, '""') : line)) flag(index + 1, pieceMessage);
    });
    errors.push(...[...flagged].sort((a, b) => a[0] - b[0]).map(([, message]) => message));
  }
  return { links, errors };
}

/** Requests each distinct URL once (GET, no retries), following redirects only on the same origin under `base`. */
export async function checkHelpLinks(urls, { fetch = globalThis.fetch, timeoutMs = TIMEOUT_MS, base = HELP_SITE_BASE } = {}) {
  const checked = [...new Set(urls)];
  const failures = [];
  for (const url of checked) {
    const reason = await failureFor(url, fetch, timeoutMs, base);
    if (reason) failures.push({ url, reason });
  }
  return { checked, failures };
}

async function failureFor(url, fetch, timeoutMs, base) {
  const origin = new URL(url).origin;
  let current = url;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
    let response;
    try {
      response = await fetch(current, { method: "GET", redirect: "manual", signal: AbortSignal.timeout(timeoutMs) });
    } catch (error) {
      return `network error: ${error?.cause?.message ?? error?.message ?? String(error)}`;
    }
    if (response.status === 200) return null;
    const location = response.headers?.get?.("location");
    if (response.status >= 300 && response.status < 400 && location) {
      let next;
      try {
        next = new URL(location, current);
      } catch {
        return `HTTP ${response.status} redirects to an invalid location: ${JSON.stringify(location)}`;
      }
      if (next.origin !== origin) return `HTTP ${response.status} redirects to another host: ${next.href}`;
      if (!next.href.startsWith(base)) return `HTTP ${response.status} redirects outside ${base}: ${next.href}`;
      current = next.href;
      continue;
    }
    return `HTTP ${response.status}`;
  }
  return `more than ${MAX_REDIRECTS} redirects`;
}

/**
 * Every scanned file at `target` (a file or a directory), {path relative to `base`, text}; a symbolic link is
 * {path, symlink: true}. Skips dot names, SKIPPED_EXTENSIONS and the folders `skipFolder` names.
 */
function filesAt(target, base, skipFolder = () => false) {
  const sources = [];
  const visit = (full) => {
    const path = relative(base, full);
    const stat = lstatSync(full);
    if (stat.isSymbolicLink()) sources.push({ path, text: "", symlink: true });
    else if (stat.isDirectory()) {
      if (skipFolder(path)) return;
      for (const name of readdirSync(full)) if (!name.startsWith(".")) visit(join(full, name));
    } else if (stat.isFile() && !SKIPPED_EXTENSIONS.includes(extname(full).toLowerCase())) {
      sources.push({ path, text: readFileSync(full, "utf8") });
    }
  };
  visit(target);
  return sources;
}

const byPath = (a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0);
const exists = (path) => { try { lstatSync(path); return true; } catch { return false; } };

/** The scanned files of SCAN_ROOTS in the repository at `repo`, paths relative to it, sorted. */
export function shippedSources(repo) {
  return SCAN_ROOTS.map((root) => join(repo, root)).filter(exists)
    .flatMap((target) => filesAt(target, repo, (path) => SKIPPED_FOLDER.test(path)))
    .filter((source) => !basename(source.path).startsWith(".")).sort(byPath);
}

/**
 * CLI: `check-help-links.mjs [--repo <repository>] [--root <dir>] [--base <help-site base URL>]`. Scans SCAN_ROOTS in
 * the repository (default: this one), or every file under `--root` instead. Returns the exit code.
 */
export async function main(argv = process.argv.slice(2), { fetch = globalThis.fetch, stdout = process.stdout, stderr = process.stderr } = {}) {
  const options = { repo: fileURLToPath(new URL("../../", import.meta.url)), root: undefined, base: HELP_SITE_BASE };
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i]?.replace(/^--/, "");
    if (!Object.hasOwn(options, key) || argv[i + 1] === undefined) {
      stderr.write(`::error::usage: check-help-links.mjs [--repo <dir>] [--root <dir>] [--base <url>]\n`);
      return 2;
    }
    options[key] = argv[i + 1];
  }
  const scanned = options.root ?? options.repo;
  const sources = options.root
    ? filesAt(resolve(options.root), resolve(options.root)).sort(byPath)
    : shippedSources(resolve(options.repo));
  const { links, errors } = helpLinksIn(sources, options.base);
  if (errors.length || links.length === 0) {
    for (const error of errors) stderr.write(`::error::${error}\n`);
    if (links.length === 0) stderr.write(`::error::no help links to ${options.base} found under ${scanned}\n`);
    return 1;
  }
  const { checked, failures } = await checkHelpLinks(links.map((link) => link.url), { fetch, base: options.base });
  for (const url of checked) {
    if (failures.some((failure) => failure.url === url)) continue;
    stdout.write(`200 ${url}\n`);
  }
  for (const { url, reason } of failures) {
    const where = links.filter((link) => link.url === url).map((link) => `${link.path}:${link.line}`).join(", ");
    stderr.write(`::error::${url} (linked from ${where}) failed: ${reason}\n`);
  }
  return failures.length ? 1 : 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = await main();
}
