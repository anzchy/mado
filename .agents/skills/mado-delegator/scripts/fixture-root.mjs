// #1159 stub: signatures only. The behavior lands with the 1159-WI-1 receipt.
export const FIXTURE_ROOT_ENV = 'MADO_TEST_FIXTURE_ROOT';
export const TMP_ROOTS = ['/tmp', '/private/tmp'];

export function isUnder(_child, _parent) { throw new Error('fixture-root: not implemented (#1159 stub)'); }
export function cacheFixtureDir(_home, _platform) { throw new Error('fixture-root: not implemented (#1159 stub)'); }
export function resolveFixtureRoot(_options = {}) { throw new Error('fixture-root: not implemented (#1159 stub)'); }
