#!/usr/bin/env node
// #910 stub: signatures only (Stub-For: i910-WI-1).
export const SIGNING_ENVIRONMENT = 'release-signing';
export const SIGNING_SECRETS = Object.freeze(['APPLE_ID', 'APPLE_APP_SPECIFIC_PASSWORD', 'DEVELOPER_ID_P12_BASE64',
  'DEVELOPER_ID_P12_PASSWORD', 'KEYCHAIN_PASSWORD', 'SPARKLE_ED_PRIVATE_KEY']);

export function scanWorkflow(_text) {
  throw new Error('not implemented (#910 WI-1)');
}

export function checkWorkflow(_text, _file) {
  throw new Error('not implemented (#910 WI-1)');
}

export function checkWorkflowDir(_dir) {
  throw new Error('not implemented (#910 WI-1)');
}
