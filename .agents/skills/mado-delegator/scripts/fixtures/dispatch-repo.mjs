import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// Build each history once while its primary has no linked worktree. Each
// scenario receives its own copied object store, refs, index and config;
// git worktree add then creates backlinks only inside that copy.
// The copied primary index retains template stat data. These fixtures read
// refs and objects there; do not use its index for diff-index assertions.
function createTemplate(prefix, build) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), prefix)));
  const primary = path.join(root, 'primary');
  fs.mkdirSync(primary);
  let history;
  try {
    history = build(primary);
    const links = path.join(primary, '.git', 'worktrees');
    if (fs.existsSync(links) && fs.readdirSync(links).length) {
      throw new Error('dispatch template contains linked worktrees');
    }
  } catch (error) {
    fs.rmSync(root, { recursive: true, force: true });
    throw error;
  }
  return {
    ...history,
    copyTo(destination) { fs.cpSync(primary, destination, { recursive: true, force: false, errorOnExist: true }); },
    cleanup() { fs.rmSync(root, { recursive: true, force: true }); },
  };
}

export function createDispatch930RepoFixture(git) {
  const template = createTemplate('mado-i930-template-', repo => {
    git(repo, 'init', '-q', '-b', 'main');
    git(repo, 'commit', '-q', '--allow-empty', '-m', 'base');
    git(repo, 'switch', '-q', '-c', 'task/930-demo', 'main');
    git(repo, 'commit', '-q', '--allow-empty', '-m', 'task work');
    const head = git(repo, 'rev-parse', 'HEAD');
    git(repo, 'switch', '-q', '--detach', 'main');
    return { head };
  });
  return {
    create(home, wt) {
      template.copyTo(home);
      fs.mkdirSync(path.dirname(wt), { recursive: true });
      git(home, 'worktree', 'add', '-q', wt, 'task/930-demo');
      return { head: template.head };
    },
    cleanup: template.cleanup,
  };
}

export function createAgy1005RepoFixture(git) {
  const template = createTemplate('mado-i1005-template-', repo => {
    git(repo, 'init', '-q', '-b', 'main');
    fs.mkdirSync(path.join(repo, 'src'));
    fs.writeFileSync(path.join(repo, 'src', 'a.txt'), 'one\n');
    git(repo, 'add', 'src/a.txt');
    git(repo, 'commit', '-q', '-m', 'base');
    const base = git(repo, 'rev-parse', 'HEAD');
    git(repo, 'switch', '-q', '-c', 'task/1005-demo', 'main');
    fs.writeFileSync(path.join(repo, 'src', 'b.txt'), 'x\n');
    git(repo, 'add', 'src/b.txt');
    git(repo, 'commit', '-q', '-m', 'add b');
    const c1 = git(repo, 'rev-parse', 'HEAD');
    fs.writeFileSync(path.join(repo, 'src', 'a.txt'), 'two\n');
    git(repo, 'commit', '-q', '-am', 'fix a');
    const head = git(repo, 'rev-parse', 'HEAD');
    git(repo, 'switch', '-q', '--detach', 'main');
    return { base, c1, head };
  });
  return {
    create(repo, wt) {
      template.copyTo(repo);
      fs.mkdirSync(path.dirname(wt), { recursive: true });
      git(repo, 'worktree', 'add', '-q', wt, 'task/1005-demo');
      return { base: template.base, c1: template.c1, head: template.head };
    },
    cleanup: template.cleanup,
  };
}
