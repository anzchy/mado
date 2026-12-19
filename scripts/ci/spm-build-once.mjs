#!/usr/bin/env node
// #1157 option D: one SwiftPM job builds once, then runs MacUI and non-UI with --skip-build.
// Stub (Stub-For: 1157-WI-1): signatures only.
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MACUI_SKIP = '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.';
export const NONUI_SKIP = 'MadoMacUITests\\.';
export class XunitFormatError extends Error { constructor(message) { super(message); this.name = 'XunitFormatError'; } }
const notImplemented = () => { throw new Error('not implemented'); };
export function parseTestList(_text) { return notImplemented(); }
export function parseXunit(_xml) { return notImplemented(); }
export function groupSlice(_ids, _group, _filter) { return notImplemented(); }
export function checkGroup(_input) { return notImplemented(); }
export function verdict(_outcomes) { return notImplemented(); }
export function main(_argv, _env) { return notImplemented(); }

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2), process.env);
}
