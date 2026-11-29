import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { HELP_SITE_BASE, SCAN_ROOTS, SKIPPED_EXTENSIONS, checkHelpLinks, helpLinksIn, main, shippedSources } from "./check-help-links.mjs";

const root = fileURLToPath(new URL("../../", import.meta.url));
const script = fileURLToPath(new URL("./check-help-links.mjs", import.meta.url));

/** A fake fetch: `routes` maps URL → status (number), {status, location}, or an Error to throw. */
function fakeFetch(routes) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url: String(url), init });
    const route = routes[String(url)];
    if (route === undefined) return { status: 404, headers: new Headers() };
    if (route instanceof Error) throw route;
    if (typeof route === "number") return { status: route, headers: new Headers() };
    return { status: route.status, headers: new Headers(route.location ? { location: route.location } : {}) };
  };
  return { fetch, calls };
}

const quiet = () => { const lines = []; return { write: (text) => { lines.push(text); return true; }, text: () => lines.join("") }; };

test("finds every help-site URL literal with its file and line, and ignores other hosts", () => {
  const { links, errors } = helpLinksIn([
    { path: "App/UI/A.swift", text: [
      'enum A {',
      '    static let helpURL = URL(string: "https://anzchy.github.io/mado/screen-recording.html")!',
      '    static let termsURL = URL(string: "https://ai.baidu.com/ai-doc/REFERENCE/kk3dwjg7d")!',
      '    static let sourceURL = URL(string: "https://github.com/anzchy/mado")!',
      '}',
    ].join("\n") },
    { path: "App/UI/B.swift", text: 'let k = URL(string: "https://anzchy.github.io/mado/baidu-key.html")!\n' },
  ]);
  assert.deepEqual(errors, []);
  assert.deepEqual(links, [
    { url: "https://anzchy.github.io/mado/screen-recording.html", path: "App/UI/A.swift", line: 2 },
    { url: "https://anzchy.github.io/mado/baidu-key.html", path: "App/UI/B.swift", line: 1 },
  ]);
});

test("a help-site URL written any other way is an error naming its file and line, so no link escapes the check", () => {
  for (const text of [
    'let u = URL(string: base + "deepseek-key.html")!\nlet base = "https://anzchy.github.io/mado/"\n',
    'let u = URL(string: "https://anzchy.github.io/mado/")!.appendingPathComponent("a.html")\n',
    'let u = URL(string: "http://anzchy.github.io/mado/a.html")!\n',
    'let u = URL(string: "HTTPS://ANZCHY.GITHUB.IO/mado/a.html")!\n',
    'let u = URL(string: "https://anzchy.github.io/mado/a.html?x=\\(y)")!\n',
  ]) {
    const { errors } = helpLinksIn([{ path: "App/UI/C.swift", text }]);
    assert.ok(errors.length >= 1, text);
    assert.ok(errors.every((error) => /^App\/UI\/C\.swift:\d+: /.test(error)), errors.join("\n"));
  }
});

test("the real App sources link exactly the published help pages, each of which exists in site/", () => {
  const { links, errors } = helpLinksIn(shippedSources(root));
  assert.deepEqual(errors, []);
  const pages = [...new Set(links.map((link) => link.url))].sort();
  assert.deepEqual(pages, ["baidu-key.html", "cloud-recognition.html", "deepseek-key.html", "screen-recording.html"]
    .map((page) => HELP_SITE_BASE + page));
  const published = new Set(readdirSync(join(root, "site")));
  for (const page of pages) assert.ok(published.has(page.slice(HELP_SITE_BASE.length)), page);
});

test("passes when every URL returns 200, with one GET per distinct URL and no automatic redirects", async () => {
  const a = HELP_SITE_BASE + "a.html", b = HELP_SITE_BASE + "b.html";
  const { fetch, calls } = fakeFetch({ [a]: 200, [b]: 200 });
  const result = await checkHelpLinks([a, b, a], { fetch });
  assert.deepEqual(result, { checked: [a, b], failures: [] });
  assert.deepEqual(calls.map((call) => call.url), [a, b]);
  for (const call of calls) {
    assert.equal(call.init.method, "GET");
    assert.equal(call.init.redirect, "manual");
    assert.ok(call.init.signal instanceof AbortSignal, "every request has a timeout");
  }
});

test("fails, naming the URL, for any status other than 200 and for a network error", async () => {
  const ok = HELP_SITE_BASE + "ok.html";
  for (const [route, reason] of [[404, /HTTP 404/], [500, /HTTP 500/], [204, /HTTP 204/], [new TypeError("fetch failed"), /fetch failed/]]) {
    const bad = HELP_SITE_BASE + "bad.html";
    const { fetch } = fakeFetch({ [ok]: 200, [bad]: route });
    const result = await checkHelpLinks([ok, bad], { fetch });
    assert.deepEqual(result.checked, [ok, bad]);
    assert.equal(result.failures.length, 1);
    assert.equal(result.failures[0].url, bad);
    assert.match(result.failures[0].reason, reason);
  }
});

test("follows a redirect on the same host, but a redirect to another host fails", async () => {
  const moved = HELP_SITE_BASE + "moved.html", target = HELP_SITE_BASE + "target.html";
  const away = HELP_SITE_BASE + "away.html";
  const { fetch, calls } = fakeFetch({
    [moved]: { status: 301, location: "/mado/target.html" }, [target]: 200,
    [away]: { status: 302, location: "https://example.com/mado/away.html" },
  });
  const result = await checkHelpLinks([moved, away], { fetch });
  assert.deepEqual(result.failures.map((failure) => failure.url), [away]);
  assert.match(result.failures[0].reason, /example\.com/);
  assert.ok(!calls.some((call) => call.url.startsWith("https://example.com")), "never requests the other host");

  const loop = HELP_SITE_BASE + "loop.html";
  const looping = fakeFetch({ [loop]: { status: 302, location: loop } });
  const looped = await checkHelpLinks([loop], { fetch: looping.fetch });
  assert.equal(looped.failures.length, 1);
  assert.match(looped.failures[0].reason, /redirect/i);
  assert.ok(looping.calls.length <= 6, "redirects are bounded");
});

test("main fails closed: no links found, or a link written another way, is a failure before any request", async () => {
  for (const files of [{ "A.swift": "let x = 1\n" }, { "A.swift": 'let u = URL(string: base + "a.html")! // https://anzchy.github.io/mado/\n' }]) {
    const dir = mkdtempSync(join(tmpdir(), "mado-help-links-"));
    try {
      for (const [name, text] of Object.entries(files)) writeFileSync(join(dir, name), text);
      const { fetch, calls } = fakeFetch({});
      const stdout = quiet(), stderr = quiet();
      const code = await main(["--root", dir], { fetch, stdout, stderr });
      assert.equal(code, 1, stderr.text());
      assert.match(stderr.text(), /::error::/);
      assert.equal(calls.length, 0);
    } finally { rmSync(dir, { recursive: true, force: true }); }
  }
});

/** Runs the CLI as release.yml does, against a local server and a fixture source tree. */
function runCli(args) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [script, ...args], { encoding: "utf8" });
    let stdout = "", stderr = "";
    child.stdout.on("data", (chunk) => { stdout += chunk; });
    child.stderr.on("data", (chunk) => { stderr += chunk; });
    child.on("close", (status) => resolve({ status, stdout, stderr }));
  });
}

test("the command exits 0 when every linked page returns 200 and 1, naming the URL, when one does not (seam 3)", async () => {
  const server = createServer((request, response) => {
    response.statusCode = request.url === "/mado/missing.html" ? 404 : 200;
    response.end("ok");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const base = `http://127.0.0.1:${server.address().port}/mado/`;
  const dir = mkdtempSync(join(tmpdir(), "mado-help-links-"));
  try {
    mkdirSync(join(dir, "UI"));
    writeFileSync(join(dir, "UI", "Settings.swift"), `let a = URL(string: "${base}a.html")!\nlet b = URL(string: "${base}b.html")!\n`);
    const pass = await runCli(["--root", dir, "--base", base]);
    assert.equal(pass.status, 0, pass.stderr);
    assert.match(pass.stdout, new RegExp(`${base}a\\.html`));
    assert.match(pass.stdout, new RegExp(`${base}b\\.html`));

    writeFileSync(join(dir, "UI", "More.swift"), `let m = URL(string: "${base}missing.html")!\n`);
    const fail = await runCli(["--root", dir, "--base", base]);
    assert.equal(fail.status, 1, fail.stdout);
    assert.match(fail.stderr, new RegExp(`::error::.*${base}missing\\.html.*HTTP 404`));
    assert.match(fail.stderr, /UI\/More\.swift:1/);
  } finally {
    server.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("a help-site address split into pieces or with a computed host is an error naming its file and line (fix 1)", () => {
  for (const text of [
    'let u = URL(string: "https://anzchy.github" + ".io/mado/missing.html")!\n',
    'let u = URL(string: "https://anzchy." + "github.io/mado/missing.html")!\n',
    'let u = URL(string: "https://anzchy" + "." + "github" + ".io/mado/missing.html")!\n',
    'let u = URL(string: "https://anzchy.github"\n    + ".io/mado/missing.html")!\n',
    'let host = "ANZCHY.GitHub"\n',
    'let u = URL(string: "https://anzchy.github.io/mado/" + page)!\n',
    'let u = URL(string: "https://\\(host)/mado/missing.html")!\n',
    'let u = URL(string: "https://anzchy.\\(tld)/mado/missing.html")!\n',
    'let u = URL(string: "https://" + host + "/mado/missing.html")!\n',
    'let scheme = "https://anzchy"\n',
    'let u = URL(string: "https://anzchy.git" + rest)!\n',
  ]) {
    const { links, errors } = helpLinksIn([{ path: "App/UI/D.swift", text }]);
    assert.deepEqual(links, [], text);
    assert.ok(errors.length >= 1, text);
    assert.ok(errors.every((error) => /^App\/UI\/D\.swift:\d+: /.test(error)), errors.join("\n"));
  }
});

test("ordinary web addresses, bundle identifiers and placeholders are not errors", () => {
  const { links, errors } = helpLinksIn([{ path: "App/UI/E.swift", text: [
    'let a = Logger(subsystem: "io.github.anzchy.mado", category: "render")',
    'static let deepSeekBaseURL = "https://api.deepseek.com"',
    'var request = URLRequest(url: URL(string: Self.tokenEndpoint)!)',
    'address.placeholderString = localize("https://… (required, OpenAI-compatible)")',
    'static let sourceURL = URL(string: "https://github.com/anzchy/mado")!',
    'static let helpURL = URL(string: "https://anzchy.github.io/mado/a.html")!',
  ].join("\n") }]);
  assert.deepEqual(errors, []);
  assert.deepEqual(links.map((link) => link.line), [6]);
});

test("the scan covers Swift in Packages and the app's resources, plists and project.yml (fix 1)", async () => {
  const repo = mkdtempSync(join(tmpdir(), "mado-help-links-repo-"));
  const write = (path, text) => { mkdirSync(join(repo, path, ".."), { recursive: true }); writeFileSync(join(repo, path), text); };
  try {
    write("App/UI/A.swift", `let a = URL(string: "${HELP_SITE_BASE}a.html")!\n`);
    write("Packages/Kit/Sources/Kit/B.swift", `let b = URL(string: "${HELP_SITE_BASE}b.html")!\n`);
    write("App/Assets.xcassets/Icon.png", "anzchy.github.io binary bytes");
    const clean = helpLinksIn(shippedSources(repo));
    assert.deepEqual(clean.errors, []);
    assert.deepEqual(clean.links.map((link) => `${link.path}:${link.line}`), ["App/UI/A.swift:1", "Packages/Kit/Sources/Kit/B.swift:1"]);

    for (const path of ["App/Resources/Localizable.xcstrings", "App/Info.plist", "project.yml", "Packages/Kit/Sources/Kit/Resources/x.json"]) {
      write(path, `{\n  "help": "${HELP_SITE_BASE}c.html"\n}\n`);
      const { errors } = helpLinksIn(shippedSources(repo));
      assert.deepEqual(errors.map((error) => error.split(": ")[0]), [`${path}:2`], path);
      const { fetch, calls } = fakeFetch({});
      const stderr = quiet();
      assert.equal(await main(["--repo", repo], { fetch, stdout: quiet(), stderr }), 1, path);
      assert.match(stderr.text(), new RegExp(`::error::${path.replace(/\./g, "\\.")}:2: `));
      assert.equal(calls.length, 0);
      rmSync(join(repo, path));
    }
  } finally { rmSync(repo, { recursive: true, force: true }); }
});

test("the scanned set is stated in the script header and holds everything project.yml ships (fix 1)", () => {
  const header = readFileSync(script, "utf8").split("\n").filter((line) => line.startsWith("//")).join("\n");
  assert.ok(SCAN_ROOTS.length > 0);
  for (const scanRoot of SCAN_ROOTS) assert.ok(header.includes(scanRoot), scanRoot);

  // Every `path:` in project.yml outside a test target: the packages and the app targets' sources.
  const shipped = [];
  let section = "", testTarget = false;
  for (const line of readFileSync(join(root, "project.yml"), "utf8").split("\n")) {
    if (/^\S/.test(line)) { section = line; testTarget = false; }
    if (section === "targets:" && /^  \S/.test(line)) testTarget = false;
    if (section === "targets:" && /^    type:\s*bundle\..*test/.test(line)) testTarget = true;
    const path = /^\s*-?\s*path:\s*(\S+)\s*$/.exec(line)?.[1];
    if (path && !testTarget && (section === "packages:" || section === "targets:")) shipped.push(path);
  }
  assert.ok(shipped.includes("App") && shipped.includes("Packages/MadoKit"), shipped.join(", "));
  for (const path of shipped) assert.ok(path === "App" || path.startsWith("App/") || /^Packages\/[^/]+$/.test(path), path);

  const scanned = new Set(shippedSources(root).map((source) => source.path));
  const tracked = execFileSync("git", ["ls-files", "-z", "--", "App", ":(glob)Packages/*/Sources/**", "project.yml"], { cwd: root, encoding: "utf8" })
    .split("\0").filter(Boolean);
  assert.ok(tracked.some((path) => path.startsWith("Packages/MadoKit/Sources/")) && tracked.includes("project.yml"));
  for (const path of tracked) {
    const skipped = SKIPPED_EXTENSIONS.some((extension) => path.toLowerCase().endsWith(extension));
    assert.ok(scanned.has(path) || skipped, path);
  }
});

test("a redirect to an invalid Location fails with a reason, naming the URL and its file and line (fix 1)", async () => {
  const bad = HELP_SITE_BASE + "bad.html", ok = HELP_SITE_BASE + "ok.html";
  const { fetch } = fakeFetch({ [bad]: { status: 302, location: "http://[" }, [ok]: 200 });
  const result = await checkHelpLinks([bad, ok], { fetch }).catch((error) => ({ thrown: error }));
  assert.equal(result.thrown, undefined, String(result.thrown));
  assert.deepEqual(result.failures.map((failure) => failure.url), [bad]);
  assert.match(result.failures[0].reason, /HTTP 302 .*invalid location.*http:\/\/\[/);

  const dir = mkdtempSync(join(tmpdir(), "mado-help-links-"));
  try {
    writeFileSync(join(dir, "A.swift"), `let a = URL(string: "${bad}")!\n`);
    const stderr = quiet();
    const code = await main(["--root", dir], { fetch, stdout: quiet(), stderr }).catch((error) => error);
    assert.equal(code, 1, String(code));
    assert.match(stderr.text(), new RegExp(`::error::${bad.replace(/\./g, "\\.")} \\(linked from A\\.swift:1\\) failed: HTTP 302 .*invalid location`));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("an option name that is not one of the command's own is a usage error, prototype keys included", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mado-help-links-"));
  try {
    writeFileSync(join(dir, "A.swift"), `let a = URL(string: "${HELP_SITE_BASE}a.html")!\n`);
    for (const extra of [["--constructor", "x"], ["--toString", "x"], ["--nope", "x"], ["--base"]]) {
      const { fetch, calls } = fakeFetch({ [HELP_SITE_BASE + "a.html"]: 200 });
      const stderr = quiet();
      assert.equal(await main(["--root", dir, ...extra], { fetch, stdout: quiet(), stderr }), 2, extra.join(" "));
      assert.match(stderr.text(), /::error::usage: /);
      assert.equal(calls.length, 0);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a help-site address assembled across lines or without + is an error naming its file and line (fix 1, review)", () => {
  for (const text of [
    'let u = URL(string: "https:"\n  + "//"\n  + "anzchy.git"\n  + "hub.io/mado/missing.html")!\n',
    'let u = URL(string: "https://anzchy.git".appending("hub.io/mado/missing.html"))!\n',
    'let u = URL(string: ["https://anzchy.git", "hub.io/mado/missing.html"].joined())!\n',
    'let u = URL(string: String(format: "https://%@/mado/missing.html", host))!\n',
    'var parts = URLComponents()\nparts.host = ["anzchy", "github", "io"].joined(separator: ".")\n',
    'let u = URL(string: ["https:", "//anzchy", ".github", ".io/mado/missing.html"].joined())!\n',
  ]) {
    const { links, errors } = helpLinksIn([{ path: "App/UI/F.swift", text }]);
    assert.deepEqual(links, [], text);
    assert.ok(errors.length >= 1, text);
    assert.ok(errors.every((error) => /^App\/UI\/F\.swift:\d+: /.test(error)), errors.join("\n"));
  }
});

test("a help link changed by a method call after its literal is an error naming its file and line (fix 1, review)", () => {
  for (const text of [
    'let u = URL(string: "https://anzchy.github.io/mado/faq.html")!.appendingPathComponent("missing")\n',
    'let u = URL(string: "https://anzchy.github.io/mado/faq.html")!\n    .appending(path: "missing")\n',
    'let u = URL(string: "https://anzchy.github.io/mado/faq.html")?.deletingLastPathComponent()\n',
  ]) {
    const { errors } = helpLinksIn([{ path: "App/UI/G.swift", text }]);
    assert.ok(errors.length >= 1, text);
    assert.ok(errors.every((error) => /^App\/UI\/G\.swift:1: /.test(error)), errors.join("\n"));
  }
});

test("a symbolic link in the scanned set is an error, not skipped (fix 1, review)", async () => {
  const repo = mkdtempSync(join(tmpdir(), "mado-help-links-repo-"));
  const outside = mkdtempSync(join(tmpdir(), "mado-help-links-outside-"));
  try {
    mkdirSync(join(repo, "App", "UI"), { recursive: true });
    mkdirSync(join(repo, "Packages", "Kit", "Sources"), { recursive: true });
    writeFileSync(join(repo, "App", "UI", "A.swift"), `let a = URL(string: "${HELP_SITE_BASE}a.html")!\n`);
    writeFileSync(join(outside, "Linked.swift"), `let m = URL(string: "${HELP_SITE_BASE}missing.html")!\n`);
    for (const [name, target] of [["Linked.swift", join(outside, "Linked.swift")], ["LinkedDir", outside]]) {
      const { symlinkSync } = await import("node:fs");
      symlinkSync(target, join(repo, "App", "UI", name));
      const { errors } = helpLinksIn(shippedSources(repo));
      assert.deepEqual(errors.map((error) => error.split(": ")[0]), [`App/UI/${name}`], name);
      const { fetch, calls } = fakeFetch({ [HELP_SITE_BASE + "a.html"]: 200 });
      const stderr = quiet();
      assert.equal(await main(["--repo", repo], { fetch, stdout: quiet(), stderr }), 1, name);
      assert.match(stderr.text(), new RegExp(`::error::App/UI/${name}: `));
      assert.equal(calls.length, 0);
      rmSync(join(repo, "App", "UI", name));
    }
  } finally {
    rmSync(repo, { recursive: true, force: true });
    rmSync(outside, { recursive: true, force: true });
  }
});

test("the scan reads every package file outside Tests and build folders, nested packages included (fix 1, review)", () => {
  const repo = mkdtempSync(join(tmpdir(), "mado-help-links-repo-"));
  const write = (path, text) => { mkdirSync(join(repo, path, ".."), { recursive: true }); writeFileSync(join(repo, path), text); };
  try {
    write("App/UI/A.swift", `let a = URL(string: "${HELP_SITE_BASE}a.html")!\n`);
    write("Packages/Kit/Nested/Sources/N/N.swift", `let n = URL(string: "${HELP_SITE_BASE}n.html")!\n`);
    write("Packages/Kit/Tests/KitTests/T.swift", `let t = "${HELP_SITE_BASE}test-fixture.html"\n`);
    write("Packages/Kit/.build/debug/X.swift", `let x = "${HELP_SITE_BASE}build-output.html"\n`);
    const clean = helpLinksIn(shippedSources(repo));
    assert.deepEqual(clean.errors, []);
    assert.deepEqual(clean.links.map((link) => link.path), ["App/UI/A.swift", "Packages/Kit/Nested/Sources/N/N.swift"]);
    for (const path of ["Packages/Kit/Resources/help.json", "Packages/Kit/Package.swift"]) {
      write(path, `// see\nlet h = "${HELP_SITE_BASE}c.html"\n`);
      const { errors } = helpLinksIn(shippedSources(repo));
      assert.deepEqual(errors.map((error) => error.split(": ")[0]), [`${path}:2`], path);
      rmSync(join(repo, path));
    }
  } finally { rmSync(repo, { recursive: true, force: true }); }
});

test("a redirect that leaves the help-site base path fails even when the target answers 200 (fix 1, review)", async () => {
  const root200 = new URL("/", HELP_SITE_BASE).href, other = new URL("/other/a.html", HELP_SITE_BASE).href;
  const toRoot = HELP_SITE_BASE + "gone.html", toOther = HELP_SITE_BASE + "moved.html", inside = HELP_SITE_BASE + "old.html";
  const { fetch, calls } = fakeFetch({
    [toRoot]: { status: 301, location: "/" }, [root200]: 200,
    [toOther]: { status: 302, location: "/other/a.html" }, [other]: 200,
    [inside]: { status: 301, location: "/mado/new.html" }, [HELP_SITE_BASE + "new.html"]: 200,
  });
  const result = await checkHelpLinks([toRoot, toOther, inside], { fetch });
  assert.deepEqual(result.failures.map((failure) => failure.url), [toRoot, toOther]);
  for (const failure of result.failures) assert.match(failure.reason, /outside https:\/\/anzchy\.github\.io\/mado\//);
  assert.ok(!calls.some((call) => call.url === root200 || call.url === other), "never requests the page outside the base");
});
