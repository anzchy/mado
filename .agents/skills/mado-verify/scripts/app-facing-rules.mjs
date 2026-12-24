// D06: One rules-at-two-commits interface for the later execution adapters.
export const RULES_PATH = '.agents/skills/mado-verify/scripts/app-facing-rules.json';

export function appFacingAtCommits({ worktree, mergeBase, head, paths }) {
  throw new Error('D06 implementation pending');
}
