// #1038: pure rule checks over Git and record evidence supplied by the trusted validator.
const recordPath = path => path.startsWith('docs/validation/') && path.length > 'docs/validation/'.length;
const markdownRecord = path => recordPath(path) && path.endsWith('.md');
const ledgerPath = path => ['docs/feature-ledger.md', 'docs/feature-ledger.html'].includes(path);
const fail = (kind, reason) => ({ok:false, kind, reason:`${reason}; an owner exception must be written in the PR body by the owner (rule, reason, scope)`});

// Match the ledger renderer's seven-column Markdown grammar: escaped pipes and
// pipes inside code spans are cell contents, not delimiters.
function ledgerCells(line) {
  const result=[];
  let cell='', code=false;
  const source=line.trim().replace(/^\|/,'').replace(/\|$/,'');
  for (let i=0;i<source.length;i++) {
    const char=source[i];
    if (char==='`' && source[i-1]!=='\\') code=!code;
    if (char==='|' && !code && source[i-1]!=='\\') { result.push(cell.trim().replaceAll('\\|','|')); cell=''; }
    else cell+=char;
  }
  result.push(cell.trim().replaceAll('\\|','|'));
  return result;
}

export function ledgerPromotions(diff) {
  const old=new Map(), added=[];
  for (const line of diff.split(/\r?\n/)) {
    if (!/^[+-]\|/.test(line)) continue;
    const cells=ledgerCells(line.slice(1));
    if (!/^[A-Z][A-Z0-9-]*-\d{2}$/.test(cells[0] ?? '')) continue;
    if (cells.length!==7 || !['Shipped','Partial','Stub','Absent','Unknown'].includes(cells[2]))
      throw Error(`docs/feature-ledger.md row ${cells[0]} has invalid columns or status`);
    if (line[0]==='-') old.set(cells[0],cells[2]);
    else added.push([cells[0],cells[2]]);
  }
  return added.filter(([id,status])=>status==='Shipped' && old.get(id)!=='Shipped').map(([id])=>id);
}

// Git trailers form the final paragraph. Continuation lines fold into the
// preceding value before any rule validates that value.
function commitTrailers(message) {
  const paragraphs=(message ?? '').trim().split(/\r?\n[ \t]*\r?\n/);
  const lines=paragraphs.at(-1)?.split(/\r?\n/) ?? [];
  const trailers=[];
  for (const line of lines) {
    const pair=/^([A-Za-z][A-Za-z0-9-]*):[ \t]+(.+)$/.exec(trailers.length ? line : line.trimStart());
    if (pair) trailers.push({key:pair[1].toLowerCase(),value:pair[2].trim()});
    else if (trailers.length && /^[ \t]+\S/.test(line))
      trailers.at(-1).value+=` ${line.trim()}`;
    else return [];
  }
  return trailers;
}

export function checkPRKind({paths,commits,ledgerDiff='',records={},containsCommit,base}) {
  if (!Array.isArray(paths)) return fail('unknown','PR changed paths are unavailable');
  if (!Array.isArray(commits)) return fail('unknown','PR commits are unavailable');
  if (!paths.length && !commits.length) return {ok:true,kind:'code'}; // Historical zero-diff Gates fixtures.
  if (!commits.length) return fail('unknown','PR has no commits to check');
  const touched=paths.filter(recordPath);
  const other=paths.filter(path=>!recordPath(path) && !ledgerPath(path));
  const kind=touched.length && other.length?'mixed':touched.length?'validation':'code';
  if (kind==='mixed') return fail(kind,`mixed PR: docs/validation/** and ${other[0]}`);
  const trailersByCommit=commits.map(commit=>[commit,commitTrailers(commit.message)]);
  if (kind==='code') {
    for (const [commit,trailers] of trailersByCommit) if (trailers.some(trailer=>trailer.key==='validated-by'))
      return fail(kind,`code PR commit ${commit.sha ?? 'unknown'} carries Validated-by`);
  } else {
    for (const [commit,pairs] of trailersByCommit) {
      const trailers=pairs.filter(trailer=>trailer.key==='validated-by');
      if (trailers.length!==1 || !/^[^\s]+[ \t]+run=[^\s]+$/.test(trailers[0].value))
        return fail(kind,`validation commit ${commit.sha ?? 'unknown'} needs one final-paragraph Validated-by: <role> run=<id> trailer`);
    }
    const present=touched.filter(path=>Object.hasOwn(records,path));
    const markdown=present.filter(markdownRecord);
    if (!present.length || !markdown.length)
      return fail(kind,`docs/validation/** needs a Markdown record present at HEAD (changed paths: ${touched.join(', ')})`);
    for (const path of markdown) {
      const tested=/^Tested-source-SHA:[ \t]*([0-9a-f]{40})[ \t]*$/im.exec(records[path] ?? '')?.[1];
      if (!tested)
        return fail(kind,`${path} needs Tested-source-SHA: <40-hex commit>`);
      if (!base || typeof containsCommit!=='function' || !containsCommit(tested,base))
        return fail(kind,`${path} Tested-source-SHA ${tested} must be a commit reachable from base ${base ?? 'unknown'}`);
      const optionalFix=/^Fix-SHA:[ \t]*([0-9a-f]{40})[ \t]*$/im.exec(records[path] ?? '')?.[1];
      if (optionalFix && !containsCommit(optionalFix,base))
        return fail(kind,`${path} Fix-SHA ${optionalFix} must be a commit reachable from base ${base}`);
    }
  }
  let promotions;
  try { promotions=ledgerPromotions(ledgerDiff); }
  catch (error) { return fail(kind,error.message); }
  if (promotions.length && kind==='code') return fail(kind,`docs/feature-ledger.md row ${promotions[0]} promoted to Shipped in code PR`);
  if (promotions.length) {
    const markdown=touched.filter(path=>markdownRecord(path) && Object.hasOwn(records,path));
    for (const path of markdown) {
      const contents=records[path];
      const tested=/^Tested-source-SHA:[ \t]*([0-9a-f]{40})[ \t]*$/im.exec(contents)?.[1];
      const fix=/^Fix-SHA:[ \t]*([0-9a-f]{40})[ \t]*$/im.exec(contents)?.[1];
      if (!fix) return fail(kind,`${path} needs Fix-SHA: <40-hex commit> in the record for Shipped`);
      for (const [field,value] of [['Fix-SHA',fix],['Tested-source-SHA',tested]]) {
        if (!value || !base || typeof containsCommit!=='function' || !containsCommit(value,base))
          return fail(kind,`${path} ${field} ${value ?? 'missing'} must be a commit reachable from base ${base ?? 'unknown'}`);
      }
      if (!containsCommit(fix,tested)) return fail(kind,`${path}: Tested-source-SHA ${tested} does not contain Fix-SHA ${fix}`);
    }
  }
  return {ok:true,kind};
}
