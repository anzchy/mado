import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual } from 'node:util';
import { planDiagnostic, freezeProduct, verifyProduct, compareTests } from './spm-reuse.mjs';

export function parseTestList(value) {
  if (typeof value !== 'string') throw new Error('invalid test list');
  const ids = value.trim().split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  if (!ids.length) throw new Error('empty test list');
  const seen = new Set();
  for (const id of ids) {
    if (!/^Mado(?:MacUI|Core|Application|Infrastructure)Tests\.[^\s]+$/.test(id))
      throw new Error('invalid binary test ID: ' + id);
    if (seen.has(id)) throw new Error('duplicate binary test ID: ' + id);
    seen.add(id);
  }
  return ids;
}

const decode = value => value.replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&lt;/g, '<')
  .replace(/&gt;/g, '>').replace(/&amp;/g, '&');
function attributes(tag) {
  const result = {};
  for (const [, name, value] of tag.matchAll(/([A-Za-z][\w:-]*)="([^"]*)"/g)) {
    if (Object.hasOwn(result, name)) throw new Error('duplicate XML attribute: ' + name);
    result[name] = decode(value);
  }
  return result;
}

const EXPECTED_SOURCE_GATES = Object.freeze({
  'MadoApplicationTests.issue693MeasureMosaicMinimum()': {
    sourcePath: 'Packages/MadoKit/Tests/MadoApplicationTests/RedactionMinimumMeasurement.swift',
    environmentKey: 'MADO_693_MEASURE', sourceEnableCondition: 'env-present',
  },
  'MadoInfrastructureTests.measureRealPhotoDecodesAndConcurrency()': {
    sourcePath: 'Packages/MadoKit/Tests/MadoInfrastructureTests/DecodeMeasurementTests.swift',
    environmentKey: 'PICSEE_DECODE_MEASURE', sourceEnableCondition: 'env-equals-1',
  },
});

function checkedSourceGates({ policy, observed } = {}) {
  const expectedIDs = Object.keys(EXPECTED_SOURCE_GATES);
  if (!policy || !observed || !SHA40.test(policy.head) || policy.head !== observed.head ||
      !SHA40.test(policy.packageTreeOid) || policy.packageTreeOid !== observed.packageTreeOid ||
      !Array.isArray(policy.entries) || policy.entries.length !== expectedIDs.length)
    throw new Error('expected skip policy head or package tree mismatch');
  const found = new Map();
  for (const entry of policy.entries) {
    const shape = EXPECTED_SOURCE_GATES[entry?.id];
    if (!shape || found.has(entry.id)) throw new Error('unknown or duplicate expected skip policy ID');
    if (entry.sourcePath !== shape.sourcePath || entry.environmentKey !== shape.environmentKey ||
        entry.sourceEnableCondition !== shape.sourceEnableCondition ||
        !SHA256.test(entry.sourceSha256) ||
        observed.sourceHashes?.[shape.sourcePath] !== entry.sourceSha256 ||
        typeof entry.explanation !== 'string' || !entry.explanation.trim())
      throw new Error('expected skip source hash or policy mismatch');
    if (!Object.hasOwn(observed.environment ?? {}, shape.environmentKey) ||
        (observed.environment[shape.environmentKey] !== null &&
         typeof observed.environment[shape.environmentKey] !== 'string'))
      throw new Error('expected skip environment capture missing');
    found.set(entry.id, entry);
  }
  if (found.size !== expectedIDs.length) throw new Error('expected skip policy incomplete');
  return found;
}

const SHA40 = /^[0-9a-f]{40}$/;
const SHA256 = /^[0-9a-f]{64}$/;

export function parseXunit(xml, skipEvidence) {
  if (typeof xml !== 'string' || !/<testsuites\b/.test(xml) || !/<\/testsuites>\s*$/.test(xml))
    throw new Error('incomplete xUnit XML');
  const root = attributes(xml.match(/<testsuites\b[^>]*>/)?.[0] ?? '');
  const suites = [...xml.matchAll(/<testsuite\b[^>]*>/g)].map(match => attributes(match[0]));
  if (!suites.length) throw new Error('empty xUnit suites');
  const numbers = suites.map(suite => ({
    tests: Number(suite.tests), skipped: suite.skipped === undefined ? null : Number(suite.skipped),
  }));
  if (numbers.some(n => !Number.isSafeInteger(n.tests) || n.tests < 0 ||
      (n.skipped !== null && (!Number.isSafeInteger(n.skipped) || n.skipped < 0)))) throw new Error('invalid xUnit suite count');
  const cases = [];
  const sourceGates = skipEvidence == null ? null : checkedSourceGates(skipEvidence);
  let failureNodes = 0, errorNodes = 0;
  const seen = new Set();
  const regex = /<testcase\b([^>]*?)(?:\/>|>([\s\S]*?)<\/testcase>)/g;
  for (const match of xml.matchAll(regex)) {
    const attrs = attributes(match[1]);
    if (!attrs.classname || !attrs.name) throw new Error('xUnit testcase identity missing');
    const id = attrs.classname + (attrs.classname.includes('.') ? '/' : '.') + attrs.name;
    if (seen.has(id)) throw new Error('duplicate xUnit test ID: ' + id);
    seen.add(id);
    const body = match[2] ?? '';
    const skipped = body.match(/<skipped\b([^>]*?)(?:\/>|>([\s\S]*?)<\/skipped>)/);
    const failure = /<failure\b/.test(body), error = /<error\b/.test(body);
    const failed = failure || error;
    if ((skipped && failed) || (failure && error)) throw new Error('xUnit test has conflicting status');
    if (failure) failureNodes += 1;
    if (error) errorNodes += 1;
    const row = { id, status: failed ? 'failed' : skipped ? 'skipped' : 'passed' };
    if (skipped) {
      const reason = attributes(skipped[1]).message ?? decode(skipped[2]?.trim() ?? '');
      if (reason) row.reason = reason;
      else {
        const gate = sourceGates?.get(id);
        if (!gate) throw new Error('xUnit skip reason missing or unknown expected source gate');
        const actualValue = skipEvidence.observed.environment[gate.environmentKey];
        const enabled = gate.sourceEnableCondition === 'env-present' ? actualValue !== null : actualValue === '1';
        if (enabled) throw new Error('xUnit skipped an enabled source environment gate');
        row.nativeReason = null;
        row.reason = gate.explanation;
        row.reasonKind = 'source-gate';
        row.sourceGate = { head: skipEvidence.observed.head, packageTreeOid: skipEvidence.observed.packageTreeOid,
          sourcePath: gate.sourcePath, sourceSha256: gate.sourceSha256, environmentKey: gate.environmentKey,
          sourceEnableCondition: gate.sourceEnableCondition, actualValue };
      }
    }
    cases.push(row);
  }
  const suiteTests = numbers.reduce((n, row) => n + row.tests, 0);
  const suiteSkipped = numbers.reduce((n, row) => n + (row.skipped ?? 0), 0);
  const actualSkipped = cases.filter(row => row.status === 'skipped').length;
  if (!cases.length || (numbers.every(row => row.skipped !== null) && actualSkipped !== suiteSkipped) ||
      (cases.length !== suiteTests && cases.length !== suiteTests + suiteSkipped))
    throw new Error('xUnit test count mismatch');
  if (root.tests !== undefined && Number(root.tests) !== cases.length &&
      Number(root.tests) + Number(root.skipped ?? 0) !== cases.length)
    throw new Error('xUnit root count mismatch');
  for (const [label, count] of [['failures', failureNodes], ['errors', errorNodes]]) {
    const declared = suites.map(suite => suite[label]);
    if (declared.every(value => value !== undefined)) {
      const total = declared.reduce((sum, value) => sum + Number(value), 0);
      if (!Number.isSafeInteger(total) || total !== count) throw new Error(`xUnit ${label} count mismatch`);
    }
    if (root[label] !== undefined && Number(root[label]) !== count) throw new Error(`xUnit root ${label} count mismatch`);
  }
  if (/<testcase\b/g.test(xml.replace(regex, ''))) throw new Error('malformed xUnit testcase');
  return cases;
}

export function runCommand(command, args, { timeoutMs, cwd, env } = {}) {
  if (typeof command !== 'string' || !command || !Array.isArray(args) ||
      !Number.isSafeInteger(timeoutMs) || timeoutMs < 1) throw new Error('invalid subprocess invocation');
  const started = performance.now();
  const result = spawnSync(command, args, { cwd, env, encoding: 'utf8', timeout: timeoutMs,
    maxBuffer: 64 * 1024 * 1024, killSignal: 'SIGKILL' });
  const durationMs = performance.now() - started;
  if (result.error?.code === 'ETIMEDOUT' || result.signal) throw new Error('subprocess timeout or cancellation');
  if (result.error) throw result.error;
  return { firstExit: result.status, attempts: 1, stdout: result.stdout, stderr: result.stderr, durationMs };
}
const digest = file => createHash('sha256').update(fs.readFileSync(file)).digest('hex');
const call = (cmd, args, options) => {
  const result = runCommand(cmd, args, options);
  if (result.firstExit !== 0) throw new Error(cmd + ' first attempt failed: ' + result.firstExit + '\n' + result.stderr);
  return result;
};
const version = (cmd, args, options) => call(cmd, args, options).stdout.trim();

function observeSourceGates(root, head, env) {
  const packageTreeOid = version('git', ['rev-parse', 'HEAD:Packages/MadoKit'],
    { cwd: root, env, timeoutMs: 10_000 });
  const sourceHashes = Object.fromEntries(Object.values(EXPECTED_SOURCE_GATES).map(gate => {
    const fileHash = digest(path.join(root, gate.sourcePath));
    const committed = call('git', ['show', `HEAD:${gate.sourcePath}`], { cwd: root, env, timeoutMs: 10_000 });
    if (fileHash !== createHash('sha256').update(committed.stdout).digest('hex'))
      throw new Error('expected skip source differs from committed head: ' + gate.sourcePath);
    return [gate.sourcePath, fileHash];
  }));
  const environment = Object.fromEntries(Object.values(EXPECTED_SOURCE_GATES).map(gate => [
    gate.environmentKey, Object.hasOwn(env, gate.environmentKey) ? env[gate.environmentKey] : null,
  ]));
  return { head, packageTreeOid, sourceHashes, environment };
}

function loadSkipEvidence(skipPolicyPath, observed) {
  if (skipPolicyPath === undefined) return null;
  if (!path.isAbsolute(skipPolicyPath)) throw new Error('expected skip policy path must be absolute');
  const stat = fs.lstatSync(skipPolicyPath);
  if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('expected skip policy must be a regular file');
  const bytes = fs.readFileSync(skipPolicyPath);
  const policy = JSON.parse(bytes.toString('utf8'));
  checkedSourceGates({ policy, observed });
  return { policy, observed, policySha256: createHash('sha256').update(bytes).digest('hex'),
    policyPath: skipPolicyPath };
}

function loadCapacityEvidence(capacityPlanPath, observed) {
  if (capacityPlanPath === undefined) return null;
  if (!path.isAbsolute(capacityPlanPath)) throw new Error('capacity plan path must be absolute');
  const stat = fs.lstatSync(capacityPlanPath);
  if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('capacity plan must be a regular file');
  const bytes = fs.readFileSync(capacityPlanPath);
  const plan = JSON.parse(bytes.toString('utf8'));
  const evidence = { plan, observed, path: capacityPlanPath,
    sha256: createHash('sha256').update(bytes).digest('hex') };
  checkDiskBudget(9 * 1024 ** 3, 'start', evidence);
  return evidence;
}

export function localRun({ root, head, scratch, output, env = process.env, timeoutMs = 1_500_000,
  skipPolicyPath, capacityPlanPath,
  availableBytes = () => { const stat = fs.statfsSync(root); return stat.bavail * stat.bsize; } }) {
  if (fs.existsSync(output)) throw new Error('output already exists; refusing overwrite');
  if (fs.existsSync(scratch)) throw new Error('scratch already exists; cold build required');
  if (capacityPlanPath === undefined) checkDiskBudget(availableBytes(), 'start');
  const actualHead = version('git', ['rev-parse', 'HEAD'], { cwd: root, env, timeoutMs: 10_000 });
  if (head !== actualHead) throw new Error('head mismatch with checkout');
  const observed = observeSourceGates(root, head, env);
  const skipEvidence = loadSkipEvidence(skipPolicyPath, observed);
  const capacityEvidence = loadCapacityEvidence(capacityPlanPath, observed);
  if (capacityEvidence) checkDiskBudget(availableBytes(), 'start', capacityEvidence);
  const host = {
    arch: process.arch,
    xcode: version('xcodebuild', ['-version'], { cwd: root, env, timeoutMs: 10_000 }),
    swift: version('xcrun', ['swift', '--version'], { cwd: root, env, timeoutMs: 10_000 }),
    sdk: version('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { cwd: root, env, timeoutMs: 10_000 }),
  };
  const plan = planDiagnostic({ head, ...host, scratch, output });
  plan.skipObservation = observed;
  plan.skipPolicy = skipEvidence && { path: skipEvidence.policyPath, sha256: skipEvidence.policySha256,
    policy: skipEvidence.policy };
  plan.capacityPlan = capacityEvidence && { ...capacityEvidence.plan, path: capacityEvidence.path,
    sha256: capacityEvidence.sha256 };
  fs.mkdirSync(output, { recursive: false });
  fs.writeFileSync(path.join(output, 'plan.json'), JSON.stringify(plan, null, 2) + '\n');
  const options = { cwd: root, env, timeoutMs };
  const build = runCommand(plan.build[0], plan.build.slice(1), options);
  fs.writeFileSync(path.join(output, 'build.log'), build.stdout + build.stderr);
  if (build.firstExit !== 0) throw new Error('build first attempt failed: ' + build.firstExit);
  checkDiskBudget(availableBytes(), 'during', capacityEvidence);
  const common = plan.build.slice(2, -1);
  const binPath = version('swift', ['build', ...common, '--show-bin-path'], options);
  if (!path.isAbsolute(binPath) || !binPath.startsWith(scratch + path.sep)) throw new Error('binary path outside scratch');
  const binary = path.join(binPath, 'MadoKitPackageTests.xctest', 'Contents', 'MacOS', 'MadoKitPackageTests');
  const relativeBinary = path.relative(scratch, binary);
  const profile = path.join(binPath, 'codecov', 'default.profdata');
  const codecovDir = path.join(binPath, 'codecov');
  const packageRaw = path.join(root, 'Packages', 'MadoKit', 'default.profraw');
  if (fs.existsSync(profile) || fs.existsSync(packageRaw) ||
      (fs.existsSync(codecovDir) && fs.readdirSync(codecovDir).some(name => name.endsWith('.profraw'))))
    throw new Error('old coverage profile exists before tests');
  const product = freezeProduct(scratch, { head, host, binary: relativeBinary });
  fs.writeFileSync(path.join(output, 'product.json'), JSON.stringify(product, null, 2) + '\n');
  const listed = call('swift', ['test', ...common, 'list', '--skip-build'], options);
  fs.writeFileSync(path.join(output, 'binary-test-list.log'), listed.stdout + listed.stderr);
  const binaryIDs = parseTestList(listed.stdout);
  const selected = { macui: binaryIDs.filter(id => id.startsWith('MadoMacUITests.')),
    'non-ui': binaryIDs.filter(id => !id.startsWith('MadoMacUITests.')) };
  compareTests(binaryIDs, selected);
  const groups = {};
  for (const name of ['macui', 'non-ui']) {
    checkDiskBudget(availableBytes(), 'during', capacityEvidence);
    fs.mkdirSync(plan.groupPaths[name], { recursive: false });
    const startedAt = Date.now();
    const command = plan.groups[name];
    const result = runCommand(command[0], command.slice(1), options);
    fs.writeFileSync(path.join(plan.groupPaths[name], 'test.log'), result.stdout + result.stderr);
    fs.writeFileSync(path.join(plan.groupPaths[name], 'first-result.json'), JSON.stringify(result, null, 2) + '\n');
    if (result.firstExit !== 0) throw new Error(name + ' first test attempt failed: ' + result.firstExit);
    const actual = readXunitEvidence(path.join(plan.groupPaths[name], 'xunit.xml'), skipEvidence).cases;
    const got = actual.map(row => row.id);
    if (new Set(got).size !== got.length ||
        got.length !== selected[name].length ||
        got.some(id => !selected[name].includes(id))) throw new Error(name + ' xUnit execution set mismatch');
    if (digest(binary) !== product.binarySha256) throw new Error(name + ' binary changed after build');
    const captured = captureProfiles(codecovDir, packageRaw, plan.groupPaths[name], startedAt);
    groups[name] = { ...result, actual, ...captured, binarySha256: product.binarySha256 };
    checkDiskBudget(availableBytes(), 'during', capacityEvidence);
  }
  const summary = { head, host, build, binaryIDs, groups, productSha256: digest(path.join(output, 'product.json')) };
  fs.writeFileSync(path.join(output, 'summary.json'), JSON.stringify(summary, null, 2) + '\n');
  return summary;
}

export function archiveProduct(source, archive, manifest) {
  if (fs.existsSync(archive)) throw new Error('archive already exists; refusing overwrite');
  if (archive === source || archive.startsWith(source + path.sep)) throw new Error('archive path overlaps product');
  verifyProduct(source, manifest, { head: manifest.head, host: manifest.host });
  const result = runCommand('tar', ['-cf', archive, '-C', source, '.'], { timeoutMs: 120_000 });
  if (result.firstExit !== 0) throw new Error('product archive failed: ' + result.stderr);
  const stat = fs.statSync(archive);
  if (!stat.isFile() || stat.size === 0) throw new Error('product archive empty');
  return { sha256: digest(archive), bytes: stat.size };
}

export function restoreProduct(archive, destination, manifest, expectedHash) {
  if (fs.existsSync(destination)) throw new Error('restore destination exists; refusing overwrite');
  if (!/^[0-9a-f]{64}$/.test(expectedHash ?? '') || digest(archive) !== expectedHash)
    throw new Error('archive hash mismatch');
  const table = runCommand('tar', ['-tf', archive], { timeoutMs: 120_000 });
  if (table.firstExit !== 0) throw new Error('archive table failed: ' + table.stderr);
  const seen = new Set();
  for (const name of table.stdout.split(/\r?\n/).filter(Boolean)) {
    const stripped = name.replace(/^\.\//, '').replace(/\/$/, '');
    if (!stripped) continue;
    if (path.isAbsolute(name) || stripped.split('/').some(piece => !piece || piece === '.' || piece === '..'))
      throw new Error('unsafe archive path: ' + name);
    if (seen.has(stripped)) throw new Error('duplicate archive path: ' + name);
    seen.add(stripped);
  }
  fs.mkdirSync(destination);
  const extracted = runCommand('tar', ['-xf', archive, '-C', destination], { timeoutMs: 120_000 });
  if (extracted.firstExit !== 0) throw new Error('archive restore failed: ' + extracted.stderr);
  return verifyProduct(destination, manifest, { head: manifest.head, host: manifest.host });
}

export function checkDiskBudget(availableBytes, phase, capacityEvidence) {
  const GiB = 1024 ** 3;
  if (!Number.isFinite(availableBytes) || availableBytes < 0 || !['start', 'during'].includes(phase))
    throw new Error('invalid disk capacity observation');
  let required = phase === 'start' ? 9 * GiB : 3 * GiB;
  if (capacityEvidence != null) {
    const { plan, observed } = capacityEvidence;
    if (!plan || !observed || !SHA40.test(plan.head) || plan.head !== observed.head ||
        !SHA40.test(plan.packageTreeOid) || plan.packageTreeOid !== observed.packageTreeOid)
      throw new Error('capacity plan head or package tree mismatch');
    if (plan.forecastGiB !== 3 || plan.floorGiB !== 3)
      throw new Error('capacity plan forecast or floor is outside bounded same-package reservation');
    required = (phase === 'start' ? plan.forecastGiB + plan.floorGiB : plan.floorGiB) * GiB;
  }
  if (availableBytes < required) throw new Error(`disk space below ${phase} floor: ${Math.floor(availableBytes / GiB)} GiB < ${required / GiB} GiB`);
  return true;
}

export function readXunitEvidence(requestedPath, skipEvidence) {
  const suffix = requestedPath.replace(/\.xml$/, '-swift-testing.xml');
  if (suffix === requestedPath) throw new Error('xUnit requested path must end in .xml');
  const present = [requestedPath, suffix].filter(file => fs.existsSync(file));
  if (!present.length) throw new Error('xUnit missing');
  if (present.length !== 1) throw new Error('ambiguous duplicate xUnit outputs');
  return { path: present[0], cases: parseXunit(fs.readFileSync(present[0], 'utf8'), skipEvidence) };
}

export function captureProfiles(codecovDir, packageRaw, groupDir, startedAt) {
  const merged = path.join(codecovDir, 'default.profdata');
  if (!fs.existsSync(merged)) throw new Error('merged coverage profile missing');
  const raw = fs.readdirSync(codecovDir).filter(name => name.endsWith('.profraw'))
    .map(name => [path.join(codecovDir, name), name === 'default.profraw' ? 'profile.profraw' : name]);
  if (fs.existsSync(packageRaw)) raw.push([packageRaw, 'package.profraw']);
  if (!raw.length) throw new Error('raw coverage profile missing');
  const planned = [[merged, 'profile.profdata'], ...raw];
  for (const [source, basename] of planned) {
    const stat = fs.lstatSync(source);
    if (!stat.isFile() || stat.isSymbolicLink() || stat.size === 0 || stat.mtimeMs < startedAt - 1000)
      throw new Error('stale or invalid coverage profile: ' + basename);
    if (fs.existsSync(path.join(groupDir, basename))) throw new Error('profile destination exists; refusing overwrite');
  }
  for (const [source, basename] of planned) fs.renameSync(source, path.join(groupDir, basename));
  return { profileSha256: digest(path.join(groupDir, 'profile.profdata')),
    rawSaved: raw.map(([, basename]) => ({ path: path.join(groupDir, basename), sha256: digest(path.join(groupDir, basename)) })) };
}

function currentHost(root, env) {
  const options = { cwd: root, env, timeoutMs: 10_000 };
  return {
    arch: process.arch,
    xcode: version('xcodebuild', ['-version'], options),
    swift: version('xcrun', ['swift', '--version'], options),
    sdk: version('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], options),
  };
}

function requireCheckout(root, head, env) {
  if (version('git', ['rev-parse', 'HEAD'], { cwd: root, env, timeoutMs: 10_000 }) !== head)
    throw new Error('checkout head mismatch');
}

function binaryPath(scratch, binPath) {
  if (!path.isAbsolute(binPath) || !binPath.startsWith(scratch + path.sep)) throw new Error('binary path outside scratch');
  return path.join(binPath, 'MadoKitPackageTests.xctest', 'Contents', 'MacOS', 'MadoKitPackageTests');
}

export function produceArtifact({ root, head, scratch, output, env = process.env, timeoutMs = 1_500_000,
  availableBytes = () => { const stat = fs.statfsSync(root); return stat.bavail * stat.bsize; } }) {
  if (fs.existsSync(output) || fs.existsSync(scratch)) throw new Error('producer output or scratch exists; refusing overwrite');
  checkDiskBudget(availableBytes(), 'start');
  requireCheckout(root, head, env);
  const host = currentHost(root, env);
  const plan = planDiagnostic({ head, ...host, scratch, output });
  fs.mkdirSync(output);
  const options = { cwd: root, env, timeoutMs };
  const build = runCommand(plan.build[0], plan.build.slice(1), options);
  fs.writeFileSync(path.join(output, 'build.log'), build.stdout + build.stderr);
  if (build.firstExit !== 0) throw new Error('producer build first attempt failed: ' + build.firstExit);
  checkDiskBudget(availableBytes(), 'during');
  const common = plan.build.slice(2, -1);
  const bin = version('swift', ['build', ...common, '--show-bin-path'], options);
  const binary = binaryPath(scratch, bin);
  const manifest = freezeProduct(scratch, { head, host, binary: path.relative(scratch, binary) });
  // Listing tests may replan and mutate SwiftPM bookkeeping. Seal and verify
  // the entire pristine build before discovery touches the working copy.
  fs.writeFileSync(path.join(output, 'product.json'), JSON.stringify(manifest, null, 2) + '\n');
  checkDiskBudget(availableBytes(), 'during');
  const archive = archiveProduct(scratch, path.join(output, 'product.tar'), manifest);
  const listed = call('swift', ['test', ...common, 'list', '--skip-build'], options);
  const binaryIDs = parseTestList(listed.stdout);
  compareTests(binaryIDs, { macui: binaryIDs.filter(id => id.startsWith('MadoMacUITests.')),
    'non-ui': binaryIDs.filter(id => !id.startsWith('MadoMacUITests.')) });
  fs.writeFileSync(path.join(output, 'binary-test-list.log'), listed.stdout + listed.stderr);
  if (digest(binary) !== manifest.binarySha256) throw new Error('producer binary changed during discovery');
  const result = { head, host, manifest, binaryIDs, archive: { path: path.join(output, 'product.tar'), ...archive },
    build: { firstExit: build.firstExit, attempts: build.attempts, durationMs: build.durationMs } };
  fs.writeFileSync(path.join(output, 'producer.json'), JSON.stringify(result, null, 2) + '\n');
  return result;
}

export function consumeArtifact({ root, head, producer, group, scratch, output, env = process.env,
  skipPolicyPath, timeoutMs = 1_500_000,
  availableBytes = () => { const stat = fs.statfsSync(root); return stat.bavail * stat.bsize; } }) {
  if (!['macui', 'non-ui'].includes(group)) throw new Error('unknown group');
  if (fs.existsSync(output) || fs.existsSync(scratch)) throw new Error('consumer output or scratch exists; refusing overwrite');
  checkDiskBudget(availableBytes(), 'start');
  requireCheckout(root, head, env);
  const observed = observeSourceGates(root, head, env);
  const skipEvidence = loadSkipEvidence(skipPolicyPath, observed);
  const host = currentHost(root, env);
  if (producer?.head !== head || !isDeepStrictEqual(producer.host, host) ||
      producer.manifest?.head !== head || !isDeepStrictEqual(producer.manifest.host, host))
    throw new Error('producer head or host mismatch');
  fs.mkdirSync(output);
  fs.writeFileSync(path.join(output, 'policy-observation.json'), JSON.stringify({
    observed, policySha256: skipEvidence?.policySha256 ?? null,
    policyPath: skipEvidence?.policyPath ?? null,
  }, null, 2) + '\n');
  restoreProduct(producer.archive.path, scratch, producer.manifest, producer.archive.sha256);
  checkDiskBudget(availableBytes(), 'during');
  const plan = planDiagnostic({ head, ...host, scratch, output });
  const common = plan.build.slice(2, -1);
  const options = { cwd: root, env, timeoutMs };
  const bin = version('swift', ['build', ...common, '--show-bin-path'], options);
  const binary = binaryPath(scratch, bin);
  if (digest(binary) !== producer.manifest.binarySha256) throw new Error('restored binary mismatch');
  const codecov = path.join(bin, 'codecov');
  const packageRaw = path.join(root, 'Packages', 'MadoKit', 'default.profraw');
  const listingFiles = () => {
    const stat = p => fs.lstatSync(p, { throwIfNoEntry: false });
    const files = stat(packageRaw) ? [[packageRaw, 'package.profraw']] : [];
    if (stat(codecov)) {
      if (!stat(codecov).isDirectory() || fs.realpathSync(codecov) !== codecov)
        throw new Error('invalid coverage directory');
      for (const name of fs.readdirSync(codecov)) {
        if (name.endsWith('.profraw') || name.endsWith('.profdata'))
          files.push([path.join(codecov, name), name]);
      }
    }
    return files;
  };
  if (listingFiles().length) throw new Error('pre-existing profile before discovery');
  const listed = call('swift', ['test', ...common, 'list', '--skip-build'], options);
  if (digest(binary) !== producer.manifest.binarySha256) throw new Error('consumer binary changed during discovery');
  // SwiftPM can profile enumeration. Preserve those files outside the measured lane.
  const discovery = path.join(output, 'discovery');
  fs.mkdirSync(discovery);
  fs.writeFileSync(path.join(discovery, 'list.log'), listed.stdout + listed.stderr);
  for (const [source, name] of listingFiles()) {
    const stat = fs.lstatSync(source);
    const dest = path.join(discovery, name);
    if (!stat.isFile() || stat.nlink !== 1 || fs.realpathSync(source) !== source || fs.existsSync(dest))
      throw new Error('unsafe or duplicate discovery profile');
    fs.renameSync(source, dest);
  }
  if (listingFiles().length) throw new Error('unexpected profile after discovery');
  const binaryIDs = parseTestList(listed.stdout);
  if (!isDeepStrictEqual(binaryIDs, producer.binaryIDs)) throw new Error('restored binary test list mismatch');
  const selected = binaryIDs.filter(id => group === 'macui' ? id.startsWith('MadoMacUITests.') : !id.startsWith('MadoMacUITests.'));
  fs.mkdirSync(plan.groupPaths[group]);
  const startedAt = Date.now();
  const command = plan.groups[group];
  const first = runCommand(command[0], command.slice(1), options);
  fs.writeFileSync(path.join(output, 'first-result.json'), JSON.stringify(first, null, 2) + '\n');
  fs.writeFileSync(path.join(output, 'test.log'), first.stdout + first.stderr);
  if (first.firstExit !== 0) throw new Error(group + ' first test attempt failed: ' + first.firstExit);
  const xunit = readXunitEvidence(path.join(plan.groupPaths[group], 'xunit.xml'), skipEvidence);
  const actual = xunit.cases;
  if (actual.length !== selected.length || actual.some(row => !selected.includes(row.id) || row.status === 'failed'))
    throw new Error(group + ' test execution set or status mismatch');
  const captured = captureProfiles(path.join(bin, 'codecov'),
    path.join(root, 'Packages', 'MadoKit', 'default.profraw'), plan.groupPaths[group], startedAt);
  if (digest(binary) !== producer.manifest.binarySha256) throw new Error('test binary changed');
  checkDiskBudget(availableBytes(), 'during');
  const result = { group, head, host, binarySha256: producer.manifest.binarySha256, actual,
    skipObservation: observed, skipPolicySha256: skipEvidence?.policySha256 ?? null,
    xunitSha256: digest(xunit.path),
    firstExit: first.firstExit, attempts: first.attempts, durationMs: first.durationMs, ...captured };
  fs.writeFileSync(path.join(output, 'result.json'), JSON.stringify(result, null, 2) + '\n');
  return result;
}

export function aggregateRuns({ producer, macui, nonUI, trustedPolicy, rawXunitPaths }) {
  if (!producer?.binaryIDs?.length || !producer?.manifest?.binarySha256) throw new Error('producer evidence missing');
  if (!trustedPolicy || !SHA256.test(trustedPolicy.policySha256 ?? '') ||
      !rawXunitPaths || !['macui', 'non-ui'].every(name => typeof rawXunitPaths[name] === 'string'))
    throw new Error('independently trusted source policy and raw xUnit paths required for aggregation');
  checkedSourceGates(trustedPolicy);
  if (trustedPolicy.observed.head !== producer.head)
    throw new Error('trusted policy head mismatch');
  for (const [name, result] of [['macui', macui], ['non-ui', nonUI]]) {
    if (result?.group !== name || result.head !== producer.head || !isDeepStrictEqual(result.host, producer.host) ||
        result.binarySha256 !== producer.manifest.binarySha256)
      throw new Error(name + ' binary, host or head mismatch');
    if (result.firstExit !== 0 || result.attempts !== 1 || !result.profileSha256 ||
        !Array.isArray(result.rawSaved) || !result.rawSaved.length)
      throw new Error(name + ' first result or profile missing');
    if (result.actual.some(row => row.status === 'failed' || (row.status === 'skipped' && !row.reason)))
      throw new Error(name + ' unaccepted test result');
    const observed = result.skipObservation;
    if (!observed || observed.head !== trustedPolicy.observed.head ||
        observed.packageTreeOid !== trustedPolicy.observed.packageTreeOid ||
        !isDeepStrictEqual(observed.sourceHashes, trustedPolicy.observed.sourceHashes) ||
        result.skipPolicySha256 !== trustedPolicy.policySha256 ||
        !SHA256.test(result.xunitSha256 ?? ''))
      throw new Error(name + ' trusted policy or source observation mismatch');
    const original = readXunitEvidence(rawXunitPaths[name], { policy: trustedPolicy.policy, observed });
    if (digest(original.path) !== result.xunitSha256 || !isDeepStrictEqual(original.cases, result.actual))
      throw new Error(name + ' raw XML bytes or rows mismatch');
    for (const row of result.actual) {
      if (row.reasonKind !== 'source-gate') continue;
      const expected = EXPECTED_SOURCE_GATES[row.id];
      const observed = result.skipObservation;
      const gate = row.sourceGate;
      if (!expected || row.status !== 'skipped' || row.nativeReason !== null ||
          !SHA256.test(result.skipPolicySha256 ?? '') ||
          !observed || observed.head !== producer.head || !SHA40.test(observed.packageTreeOid ?? '') ||
          gate?.head !== observed.head || gate.packageTreeOid !== observed.packageTreeOid ||
          gate.sourcePath !== expected.sourcePath || gate.environmentKey !== expected.environmentKey ||
          gate.sourceEnableCondition !== expected.sourceEnableCondition ||
          !Object.hasOwn(observed.sourceHashes ?? {}, expected.sourcePath) ||
          !SHA256.test(observed.sourceHashes[expected.sourcePath]) ||
          gate.sourceSha256 !== observed.sourceHashes[expected.sourcePath] ||
          !Object.hasOwn(observed.environment ?? {}, expected.environmentKey) ||
          gate.actualValue !== observed.environment[expected.environmentKey] ||
          (expected.sourceEnableCondition === 'env-present' ? gate.actualValue !== null : gate.actualValue === '1'))
        throw new Error(name + ' source-gate environment or provenance mismatch');
    }
  }
  if (macui.skipPolicySha256 !== nonUI.skipPolicySha256)
    throw new Error('consumer expected skip policies differ');
  compareTests(producer.binaryIDs, { macui: macui.actual.map(row => row.id), 'non-ui': nonUI.actual.map(row => row.id) });
  return { head: producer.head, binarySha256: producer.manifest.binarySha256,
    testCount: macui.actual.length + nonUI.actual.length,
    skipped: [...macui.actual, ...nonUI.actual].filter(row => row.status === 'skipped') };
}

export function exportMergedCoverage({ binary, expectedBinarySha256, profiles, output, env = process.env }) {
  if (fs.existsSync(output)) throw new Error('coverage output exists; refusing overwrite');
  if (!Array.isArray(profiles) || profiles.length !== 2) throw new Error('two independent profiles required');
  if (!/^[0-9a-f]{64}$/.test(expectedBinarySha256 ?? '') || digest(binary) !== expectedBinarySha256)
    throw new Error('binary hash mismatch');
  const seenPaths = new Set(), seenHashes = new Set();
  for (const profile of profiles) {
    if (!profile || !/^[0-9a-f]{64}$/.test(profile.sha256 ?? '') || digest(profile.path) !== profile.sha256)
      throw new Error('profile hash mismatch');
    if (seenPaths.has(profile.path) || seenHashes.has(profile.sha256)) throw new Error('duplicate coverage profile');
    seenPaths.add(profile.path); seenHashes.add(profile.sha256);
  }
  fs.mkdirSync(output);
  const merged = path.join(output, 'merged.profdata');
  const merge = runCommand('xcrun', ['llvm-profdata', 'merge', '-sparse', ...profiles.map(p => p.path), '-o', merged],
    { env, timeoutMs: 120_000 });
  if (merge.firstExit !== 0 || merge.stderr.trim()) throw new Error('LLVM profile merge failed: ' + merge.stderr);
  if (!fs.existsSync(merged) || fs.statSync(merged).size === 0) throw new Error('merged profile missing');
  const exported = runCommand('xcrun', ['llvm-cov', 'export', '-format=lcov', '-instr-profile', merged, binary,
    '-ignore-filename-regex=(\\.build[^/]*/|/Tests/)'], { env, timeoutMs: 120_000 });
  if (exported.firstExit !== 0 || exported.stderr.trim()) throw new Error('LLVM coverage export failed: ' + exported.stderr);
  const lcov = exported.stdout;
  if (!/^SF:/m.test(lcov) || !/^FN:/m.test(lcov) || !/^FNDA:/m.test(lcov) ||
      !/^DA:/m.test(lcov) || !/^end_of_record$/m.test(lcov))
    throw new Error('incomplete LCOV production mapping');
  fs.writeFileSync(path.join(output, 'coverage.lcov'), lcov);
  const result = { lcov, lcovSha256: digest(path.join(output, 'coverage.lcov')), mergedProfileSha256: digest(merged),
    binarySha256: expectedBinarySha256, profileSha256: profiles.map(p => p.sha256) };
  fs.writeFileSync(path.join(output, 'metadata.json'), JSON.stringify({ ...result, lcov: undefined }, null, 2) + '\n');
  return result;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const mode = process.argv[2];
    const allowed = {
      'run-local': ['head', 'scratch', 'out', 'skip-policy', 'capacity-plan'], produce: ['head', 'scratch', 'out'],
      consume: ['head', 'group', 'artifact-dir', 'sha', 'scratch', 'out', 'skip-policy'],
      aggregate: ['head', 'artifact-dir', 'sha', 'macui', 'non-ui', 'scratch', 'out', 'skip-policy', 'skip-policy-sha'],
    };
    if (!Object.hasOwn(allowed, mode)) throw new Error('unknown diagnostic mode');
    const args = process.argv.slice(3), flags = {};
    const required = mode === 'run-local' ? ['head', 'scratch', 'out'] :
      mode === 'consume' ? allowed.consume.filter(key => key !== 'skip-policy') : allowed[mode];
    if (args.length < required.length * 2 || args.length > allowed[mode].length * 2)
      throw new Error('missing or extra diagnostic arguments');
    for (let index = 0; index < args.length; index += 2) {
      const key = args[index]?.replace(/^--/, '');
      if (!args[index]?.startsWith('--') || !allowed[mode].includes(key) || Object.hasOwn(flags, key) || !args[index + 1])
        throw new Error('invalid or duplicate diagnostic argument');
      flags[key] = args[index + 1];
    }
    if (Object.keys(flags).length !== args.length / 2 ||
        !required.every(key => Object.hasOwn(flags, key)))
      throw new Error('missing diagnostic argument');
    if (process.env.MADO_HEAVY_LOCK_HELD !== '1') throw new Error('native diagnostic requires the shared heavy lock');
    for (const key of ['scratch', 'out', 'artifact-dir', 'macui', 'non-ui'])
      if (flags[key] && !path.isAbsolute(flags[key])) throw new Error(key + ' must be an absolute path');
    const root = process.cwd(), head = flags.head;
    if (mode === 'run-local') {
      const result = localRun({ root, head, scratch: flags.scratch, output: flags.out,
        skipPolicyPath: flags['skip-policy'], capacityPlanPath: flags['capacity-plan'] });
      console.log(`spm-reuse: local control head=${result.head} binaryTests=${result.binaryIDs.length} macui=${result.groups.macui.actual.length} nonUI=${result.groups['non-ui'].actual.length}`);
    } else if (mode === 'produce') {
      const result = produceArtifact({ root, head, scratch: flags.scratch, output: flags.out });
      console.log(`spm-reuse: producer head=${head} archiveSha256=${result.archive.sha256} binaryTests=${result.binaryIDs.length}`);
    } else {
      const artifactDir = flags['artifact-dir'];
      const producer = JSON.parse(fs.readFileSync(path.join(artifactDir, 'producer.json'), 'utf8'));
      if (producer.archive?.sha256 !== flags.sha) throw new Error('expected archive SHA mismatch');
      producer.archive.path = path.join(artifactDir, 'product.tar');
      if (mode === 'consume') {
        const result = consumeArtifact({ root, head, producer, group: flags.group, scratch: flags.scratch,
          output: flags.out, skipPolicyPath: flags['skip-policy'] });
        console.log(`spm-reuse: consumer group=${result.group} tests=${result.actual.length} binary=${result.binarySha256}`);
      } else {
        if (fs.existsSync(flags.out) || fs.existsSync(flags.scratch)) throw new Error('aggregate output or scratch exists; refusing overwrite');
        requireCheckout(root, head, process.env);
        const trustedPolicy = loadSkipEvidence(flags['skip-policy'], observeSourceGates(root, head, process.env));
        if (!trustedPolicy || !SHA256.test(flags['skip-policy-sha'] ?? '') ||
            trustedPolicy.policySha256 !== flags['skip-policy-sha'])
          throw new Error('independent expected skip policy digest mismatch');
        const host = currentHost(root, process.env);
        if (producer.head !== head || !isDeepStrictEqual(host, producer.host)) throw new Error('aggregate head or host mismatch');
        const macui = JSON.parse(fs.readFileSync(path.join(flags.macui, 'result.json'), 'utf8'));
        const nonUI = JSON.parse(fs.readFileSync(path.join(flags['non-ui'], 'result.json'), 'utf8'));
        const report = aggregateRuns({ producer, macui, nonUI, trustedPolicy,
          rawXunitPaths: { macui: path.join(flags.macui, 'macui', 'xunit.xml'),
            'non-ui': path.join(flags['non-ui'], 'non-ui', 'xunit.xml') } });
        fs.mkdirSync(flags.out);
        restoreProduct(producer.archive.path, flags.scratch, producer.manifest, flags.sha);
        const binary = path.join(flags.scratch, producer.manifest.binary);
        const coverage = exportMergedCoverage({ binary, expectedBinarySha256: producer.manifest.binarySha256,
          profiles: [
            { path: path.join(flags.macui, 'macui', 'profile.profdata'), sha256: macui.profileSha256 },
            { path: path.join(flags['non-ui'], 'non-ui', 'profile.profdata'), sha256: nonUI.profileSha256 },
          ], output: path.join(flags.out, 'coverage') });
        fs.writeFileSync(path.join(flags.out, 'report.json'), JSON.stringify({
          ...report, lcovSha256: coverage.lcovSha256, mergedProfileSha256: coverage.mergedProfileSha256,
        }, null, 2) + '\n');
        console.log(`spm-reuse: aggregate tests=${report.testCount} lcov=${coverage.lcovSha256}`);
      }
    }
  } catch (error) {
    console.error(`spm-reuse: ${error.message}`);
    process.exitCode = 1;
  }
}
