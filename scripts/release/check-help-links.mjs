#!/usr/bin/env node
// Release gate for #889: every help-site page the app links to must answer 200 before a release is signed.
// The list comes from the app sources, not a hand-kept copy: each `URL(string: "<base>page")` literal under App/
// is one link. A help-site address written any other way is an error, so a new link cannot slip past the check.
import { readdirSync, readFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const HELP_SITE_BASE = "https://anzchy.github.io/mado/";
const MAX_REDIRECTS = 5;
const TIMEOUT_MS = 20000;

const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/**
 * The help-site links in `sources` ({path, text}[]), in source order, and an error for every other mention of the
 * help site's host (another scheme, letter case, a computed path, interpolation, or a bare string).
 */
export function helpLinksIn(sources, base = HELP_SITE_BASE) {
  const host = new URL(base).host;
  const literal = new RegExp(`URL\\(string: "(${escape(base)}[A-Za-z0-9._~/-]+)"\\)`, "g");
  const mention = new RegExp(escape(host), "gi");
  const links = [], errors = [];
  for (const { path, text } of sources) {
    text.split("\n").forEach((line, index) => {
      const at = `${path}:${index + 1}`;
      const found = [...line.matchAll(literal)];
      for (const match of found) links.push({ url: match[1], path, line: index + 1 });
      const covered = found.length;
      const mentions = (line.match(mention) ?? []).length;
      if (mentions > covered) {
        errors.push(`${at}: ${host} appears outside a URL(string: "${base}<page>") literal; write each help link as one`);
      }
    });
  }
  return { links, errors };
}

/** Requests each distinct URL once (GET, no retries), following redirects only on the same origin. */
export async function checkHelpLinks(urls, { fetch = globalThis.fetch, timeoutMs = TIMEOUT_MS } = {}) {
  const checked = [...new Set(urls)];
  const failures = [];
  for (const url of checked) {
    const reason = await failureFor(url, fetch, timeoutMs);
    if (reason) failures.push({ url, reason });
  }
  return { checked, failures };
}

async function failureFor(url, fetch, timeoutMs) {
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
      const next = new URL(location, current);
      if (next.origin !== origin) return `HTTP ${response.status} redirects to another host: ${next.href}`;
      current = next.href;
      continue;
    }
    return `HTTP ${response.status}`;
  }
  return `more than ${MAX_REDIRECTS} redirects`;
}

function swiftSources(dir) {
  const sources = [];
  const walk = (folder) => {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      const full = join(folder, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.name.endsWith(".swift")) sources.push({ path: relative(dir, full), text: readFileSync(full, "utf8") });
    }
  };
  walk(dir);
  return sources.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
}

/** CLI: `check-help-links.mjs [--root <App sources>] [--base <help-site base URL>]`. Returns the exit code. */
export async function main(argv = process.argv.slice(2), { fetch = globalThis.fetch, stdout = process.stdout, stderr = process.stderr } = {}) {
  const options = { root: fileURLToPath(new URL("../../App", import.meta.url)), base: HELP_SITE_BASE };
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i]?.replace(/^--/, "");
    if (!(key in options) || argv[i + 1] === undefined) {
      stderr.write(`::error::usage: check-help-links.mjs [--root <dir>] [--base <url>]\n`);
      return 2;
    }
    options[key] = argv[i + 1];
  }
  const { links, errors } = helpLinksIn(swiftSources(resolve(options.root)), options.base);
  if (errors.length || links.length === 0) {
    for (const error of errors) stderr.write(`::error::${error}\n`);
    if (links.length === 0) stderr.write(`::error::no help links to ${options.base} found under ${options.root}\n`);
    return 1;
  }
  const { checked, failures } = await checkHelpLinks(links.map((link) => link.url), { fetch });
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
