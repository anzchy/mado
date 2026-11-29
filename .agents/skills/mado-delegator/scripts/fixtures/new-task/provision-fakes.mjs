// #930 (from #942): fakes for new-task-worktree.sh's provisioning step. provisionFakes(repo, dir) writes a fake
// scripts/heavy-lock.sh into the fixture repo (the caller commits it) and fake npm and xcodegen into <dir>/bin; it
// returns the environment that puts the fakes first (NEW_TASK_TOOL_PATH) and logs every call to <dir>/provision.log.
// The fake lock marks its children (FAKE_UNDER_LOCK=1) so a test can tell a step ran under the lock.
// MADO_FAKE_NPM_FAIL=1 makes npm exit 1; MADO_FAKE_XCODEGEN_NOPROJECT=1 makes xcodegen exit 0 without a project.
import fs from 'node:fs';
import path from 'node:path';

export function provisionFakes(repo, dir) {
  const bin = path.join(dir, 'bin');
  const log = path.join(dir, 'provision.log');
  fs.mkdirSync(bin, { recursive: true });
  fs.mkdirSync(path.join(repo, 'scripts'), { recursive: true });
  const write = (file, body) => { fs.writeFileSync(file, `#!/bin/bash\n${body}`); fs.chmodSync(file, 0o755); };
  write(path.join(repo, 'scripts/heavy-lock.sh'),
    'printf \'heavy-lock %s cwd=%s\\n\' "$*" "$PWD" >> "${MADO_FAKE_PROVISION_LOG:-/dev/null}"\nFAKE_UNDER_LOCK=1 exec "$@"\n');
  write(path.join(bin, 'npm'),
    'printf \'npm %s cwd=%s locked=%s\\n\' "$*" "$PWD" "${FAKE_UNDER_LOCK:-0}" >> "${MADO_FAKE_PROVISION_LOG:-/dev/null}"\n'
    + '[[ ${MADO_FAKE_NPM_FAIL:-0} == 1 ]] && { echo "npm ERR! fake failure" >&2; exit 1; }\nmkdir -p node_modules\n');
  write(path.join(bin, 'xcodegen'),
    'printf \'xcodegen %s cwd=%s locked=%s\\n\' "$*" "$PWD" "${FAKE_UNDER_LOCK:-0}" >> "${MADO_FAKE_PROVISION_LOG:-/dev/null}"\n'
    + '[[ ${MADO_FAKE_XCODEGEN_NOPROJECT:-0} == 1 ]] || mkdir -p Mado.xcodeproj\n');
  return { log, env: { NEW_TASK_TOOL_PATH: bin, MADO_FAKE_PROVISION_LOG: log } };
}
