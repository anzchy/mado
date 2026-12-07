// #1038: this module has no filesystem or network access. Both CLI entry points use it.
const recordPath = path => path.startsWith('docs/validation/') && path.length > 'docs/validation/'.length;
const ledgerPath = path => ['docs/feature-ledger.md', 'docs/feature-ledger.html'].includes(path);
const fail = (kind, reason) => ({ok:false, kind, reason});

// A changed Shipped row is a promotion only when the old status was different.
export function ledgerPromotions(diff) {
  const old = new Map(), promotions = [];
  for (const line of diff.split(/\r?\n/)) {
    if (!/^[+-]\|/.test(line)) continue;
    const cells = line.slice(1).split('|').slice(1, -1).map(cell => cell.trim());
    if (cells.length < 3 || !/^[A-Z][A-Z0-9-]*-\d{2}$/.test(cells[0])) continue;
    if (line[0] === '-') old.set(cells[0], cells[2]);
    else if (cells[2] === 'Shipped' && old.get(cells[0]) !== 'Shipped') promotions.push(cells[0]);
  }
  return promotions;
}

export function checkPRKind({paths, commits, ledgerDiff='', body='', records={}, containsCommit}) {
  if (!Array.isArray(paths)) return fail('unknown','PR changed paths are unavailable');
  if (!Array.isArray(commits)) return fail('unknown','PR commits are unavailable');
  if (!paths.length && !commits.length) return {ok:true, kind:'code'}; // Existing Gates tests use a zero-commit base.
  if (!commits.length) return fail('unknown','PR has no commits to check');
  const recordFiles = paths.filter(recordPath);
  const other = paths.filter(path => !recordPath(path) && !ledgerPath(path));
  const kind = recordFiles.length && other.length ? 'mixed' : recordFiles.length ? 'validation' : 'code';
  if (kind === 'mixed') return fail(kind, `mixed PR: docs/validation/** and ${other[0]}`);
  if (kind === 'code') {
    if (recordFiles.length) return fail(kind, `code PR changes ${recordFiles[0]}`);
    for (const commit of commits) if (/^Validated-by\s*:/im.test(commit.message ?? ''))
      return fail(kind, `code PR commit ${commit.sha ?? 'unknown'} carries Validated-by`);
  } else {
    for (const commit of commits) {
      if (!/^Validated-by:\s*\S+(?:\s+.*)?\srun=\S+\s*$/im.test(commit.message ?? ''))
        return fail(kind, `validation commit ${commit.sha ?? 'unknown'} needs Validated-by: <role> run=<id>`);
    }
    for (const path of recordFiles) {
      if (Object.hasOwn(records, path) && !records[path])
        return fail(kind, `${path} is deleted or empty; validation PR needs a record file`);
      if (Object.hasOwn(records, path) && !/^Tested-source-SHA:\s*[0-9a-f]{40}\s*$/im.test(records[path]))
        return fail(kind, `${path} needs Tested-source-SHA: <40-hex commit>`);
    }
  }
  const promotions = ledgerPromotions(ledgerDiff);
  if (promotions.length && kind === 'code') return fail(kind, `ledger row ${promotions[0]} promoted to Shipped in code PR`);
  if (promotions.length) {
    if (!recordFiles.length) return fail(kind, `ledger row ${promotions[0]} needs docs/validation/**`);
    for (const path of recordFiles) {
      const contents = records[path];
      const tested = /^Tested-source-SHA:\s*([0-9a-f]{40})\s*$/im.exec(contents ?? '')?.[1];
      const fix = /^Fix-SHA:\s*([0-9a-f]{40})\s*$/im.exec(contents ?? '')?.[1] ??
        /^Fix-SHA:\s*([0-9a-f]{40})\s*$/im.exec(body)?.[1];
      if (!tested || !fix) return fail(kind, `${path} needs Tested-source-SHA and Fix-SHA (40 hex each) for Shipped`);
      if (typeof containsCommit !== 'function' || !containsCommit(fix, tested))
        return fail(kind, `${path}: tested source ${tested} does not contain fix ${fix}`);
    }
  }
  return {ok:true, kind};
}
