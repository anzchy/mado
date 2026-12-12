import fs from 'node:fs';
import path from 'node:path';

// R4 starting point: the original per-scenario histories, behind a stable API.
// Each Git invocation uses the caller's counted wrapper. Optimization will
// change this module only, after the specifications have recorded RED.
export function createDispatch930RepoFixture(git) {
  return {
    create(home, wt) {
      fs.mkdirSync(home);
      git(home, 'init', '-q', '-b', 'main');
      git(home, 'commit', '-q', '--allow-empty', '-m', 'base');
      git(home, 'switch', '-q', '--detach');
      git(home, 'worktree', 'add', '-q', '-b', 'task/930-demo', wt, 'main');
      git(wt, 'commit', '-q', '--allow-empty', '-m', 'task work');
      return { head: git(wt, 'rev-parse', 'HEAD') };
    },
    cleanup() {},
  };
}

export function createAgy1005RepoFixture(git) {
  return {
    create(repo, wt) {
      fs.mkdirSync(path.join(repo, 'src'), { recursive: true });
      git(repo, 'init', '-q', '-b', 'main');
      fs.writeFileSync(path.join(repo, 'src', 'a.txt'), 'one\n');
      git(repo, 'add', 'src/a.txt');
      git(repo, 'commit', '-q', '-m', 'base');
      const base = git(repo, 'rev-parse', 'HEAD');
      git(repo, 'switch', '-q', '--detach');
      fs.mkdirSync(path.dirname(wt), { recursive: true });
      git(repo, 'worktree', 'add', '-q', '-b', 'task/1005-demo', wt, 'main');
      fs.writeFileSync(path.join(wt, 'src', 'b.txt'), 'x\n');
      git(wt, 'add', 'src/b.txt');
      git(wt, 'commit', '-q', '-m', 'add b');
      const c1 = git(wt, 'rev-parse', 'HEAD');
      fs.writeFileSync(path.join(wt, 'src', 'a.txt'), 'two\n');
      git(wt, 'commit', '-q', '-am', 'fix a');
      const head = git(wt, 'rev-parse', 'HEAD');
      return { base, c1, head };
    },
    cleanup() {},
  };
}
