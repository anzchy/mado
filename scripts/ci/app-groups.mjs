#!/usr/bin/env node
// #1140 stub (Stub-For: 1140-WI-1): signatures only. The App groups planner turns the built bundle's enumerated test IDs
// into a deterministic two-group plan with the checked-in whole-file rule (scripts/ci/app-groups.json).
const stub = () => { throw new Error('app-groups: not implemented (#1140 stub)'); };
export const RULE_PATH = new URL('./app-groups.json', import.meta.url).pathname;
export const PLAN_KIND = 'mado-app-groups-plan';
export const MODES = Object.freeze(['two-group', 'single']);
export function labelOf(_id) { return stub(); }
export function validateRule(_rule) { return stub(); }
export function loadRule(_file) { return stub(); }
export function readSources(_root) { return stub(); }
export function sourceFileFor(_id, _sources) { return stub(); }
export function groupForFile(_file, _rule) { return stub(); }
export function buildPlan(_input) { return stub(); }
export function validatePlan(_plan, _options) { return stub(); }
export function groupOf(_plan, _group) { return stub(); }
export function exactFilter(_ids) { return stub(); }
export function groupFilter(_plan, _group) { return stub(); }
export async function main(_argv) { return stub(); }
