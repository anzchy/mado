import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';

// Pinned from variant A at prototype/1050-crop-ui (7353de5d8).
const path = 'design/prototypes/picsee-browser/states/crop-viewer.html';
const declarations = [
  ['.bar', 'bottom', '14px'],
  ['.bar', 'gap', '6px'],
  ['.bar', 'padding', '6px 8px'],
  ['.glass', 'border-radius', 'var(--radius-popover)'],
  ['.glass', 'backdrop-filter', 'blur(20px) saturate(1.6)'],
  ['.b', 'height', '28px'],
  ['.b', 'border-radius', 'var(--radius-control)'],
  ['.b', 'background', 'color-mix(in srgb,var(--color-text) 8%,transparent)'],
  ['.b.p', 'background', 'var(--color-accent-fill)'],
  ['.b.p', 'color', 'var(--color-on-accent)'],
  ['.size', 'font-variant-numeric', 'tabular-nums'],
  ['.sep', 'width', '1px'],
];

test('i1050 variant A crop bar keeps the pinned selector declarations', () => {
  assert.ok(existsSync(path), 'crop-viewer state page missing');
  const page = readFileSync(path, 'utf8');
  for (const [selector, property, value] of declarations) {
    const rule = page.match(new RegExp(`${selector.replaceAll('.', '\\.') }\\s*\\{([^}]+)\\}`))?.[1];
    assert.ok(rule, `${selector} missing`);
    assert.ok(rule.includes(`${property}:${value}`), `${selector} · ${property} · ${value}`);
  }
  for (const theme of ['theme-light', 'theme-dark']) assert.ok(page.includes(theme), theme);
});
