// #1219 (spec #1218, P7-11, EDIT-07, EDIT-08): page 39 draws the Annotate strip's button states, the busy states,
// the Result HUD (已拷贝 / 已存储为 + 在访达中显示) and 「存储…」, each by a query parameter with a stable selector.
// Runs in design:check, including shallow Linux CI checkouts; no git history is required. Font-dependent fit is only
// measured on macOS (the page's SF Pro / PingFang stack); elsewhere the test checks that nothing clips or shrinks.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { chromium } from 'playwright';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const base = 'design/prototypes/picsee-browser/states/';
const html = readFileSync(path.join(base, 'annotate.html'), 'utf8');
const readme = readFileSync(path.join(base, 'README.md'), 'utf8');
const LONG = '2026-12-24 京都伏见稻荷大社 千本鸟居 清晨长曝光 第三组 DSC_0342-annotated.jpg';

let server, browser, page, origin;
const serverErrors = [];

before(async () => {
  server = http.createServer((request, response) => {
    const file = path.join(base, decodeURIComponent(new URL(request.url, 'http://localhost').pathname));
    try {
      const bytes = readFileSync(file);
      response.setHeader('Content-Type', file.endsWith('.html') ? 'text/html' : file.endsWith('.jpg') ? 'image/jpeg' : 'application/octet-stream');
      response.end(bytes);
    } catch (error) {
      serverErrors.push(`${file}: ${error.message}`);
      response.writeHead(500);
      response.end();
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  origin = `http://127.0.0.1:${server.address().port}`;
  browser = await chromium.launch();
  page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
});

after(async () => {
  await browser?.close();
  await new Promise(resolve => server.close(resolve));
});

async function load(query = '') {
  const errors = [];
  const onError = error => errors.push(error.message);
  page.on('pageerror', onError);
  const response = await page.goto(`${origin}/annotate.html${query}`);
  await page.waitForLoadState('load');
  page.off('pageerror', onError);
  assert.equal(response.status(), 200, query);
  assert.deepEqual(serverErrors, [], 'fixture server read errors');
  assert.deepEqual(errors, [], `${query}: page errors`);
}

// Resolve a CSS colour expression in the current page (tokens of the current theme) to its computed form.
const resolve = (property, value) => page.evaluate(({ property, value }) => {
  const probe = document.createElement('i');
  probe.style.setProperty(property, value);
  document.body.append(probe);
  const out = getComputedStyle(probe).getPropertyValue(property);
  probe.remove();
  return out;
}, { property, value });

async function style(selector, ...properties) {
  const got = await page.evaluate(({ selector, properties }) => {
  const element = document.querySelector(selector);
  if (!element) return null;
  const computed = getComputedStyle(element), rect = element.getBoundingClientRect();
  return {
    rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height },
    visible: element.checkVisibility({ opacityProperty: true, visibilityProperty: true }),
    ...Object.fromEntries(properties.map(p => [p.replace(/-(\w)/g, (_, c) => c.toUpperCase()), computed.getPropertyValue(p)])),
  };
  }, { selector, properties });
  assert.ok(got, `missing ${selector}`);
  return got;
}

// page.$eval that fails by assertion, not by a thrown lookup error, when the element is missing. fn may be async.
async function evalOn(selector, fn, arg) {
  const got = await page.evaluate(async ({ selector, source, arg }) => {
    const element = document.querySelector(selector);
    return element ? { value: await (0, eval)(`(${source})`)(element, arg) } : null;
  }, { selector, source: fn.toString(), arg });
  assert.ok(got, `missing ${selector}`);
  return got.value;
}

// sRGB parsing for rgb()/rgba()/color(srgb …) computed values; returns [r, g, b, a] in 0…1.
function parse(color) {
  let m = color.match(/^rgba?\(([^)]+)\)$/);
  if (m) {
    const [r, g, b, a = 1] = m[1].split(/[ ,/]+/).filter(Boolean).map(Number);
    return [r / 255, g / 255, b / 255, a];
  }
  m = color.match(/^color\(srgb ([^)]+)\)$/);
  if (m) {
    const [r, g, b, a = 1] = m[1].split(/[ /]+/).filter(Boolean).map(Number);
    return [r, g, b, a];
  }
  throw Error(`unparsed colour ${color}`);
}
const over = (top, under) => top.slice(0, 3).map((c, i) => c * top[3] + under[i] * (1 - top[3])).concat(1);
const luminance = c => c.slice(0, 3).map(v => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4))
  .reduce((sum, v, i) => sum + v * [0.2126, 0.7152, 0.0722][i], 0);
const contrast = (a, b) => { const [x, y] = [luminance(a), luminance(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
const intersects = (a, b) => a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

test('#1219 default page: no HUD, no busy, no demo state; the viewer bar CSS stays and is never shown', async () => {
  for (const theme of ['', '?theme=dark']) {
    await load(theme);
    const state = await page.evaluate(() => ({
      hud: document.querySelector('#result-hud')?.checkVisibility() ?? null,
      busy: document.querySelectorAll('[aria-busy="true"], .is-busy, .spinner').length,
      demo: document.querySelectorAll('.is-hover, .is-pressed, .is-focus').length,
      labels: [...document.querySelectorAll('.annotate-strip .text-button')].map(b => [b.dataset.action, b.textContent.trim(), b.title]),
      bar: document.querySelector('#save-confirmation').checkVisibility(),
    }));
    assert.equal(state.hud, false, `${theme} #result-hud exists and is hidden`);
    assert.equal(state.busy, 0, `${theme} busy`);
    assert.equal(state.demo, 0, `${theme} demo states`);
    assert.deepEqual(state.labels, [['copy', '拷贝', '拷贝 ⌘C'], ['save', '存储', '存储 ⌘S'], ['done', '完成', '完成 Esc']]);
    assert.equal(state.bar, false);
  }
  // .save-confirmation (the viewer's Export / Save Copy bar) keeps its rule word for word.
  assert.match(html, /\.save-confirmation \{ position: absolute; z-index: 8; left: calc\(\(100% - 64px\) \/ 2\); top: 12px; transform: translateX\(-50%\);/);
  for (const query of ['?saved=1', '?hud=saved', '?hud=copied']) {
    await load(query);
    assert.equal((await style('#save-confirmation')).visible, false, `${query}: the 已存储为 top bar is not an Annotate state any more`);
  }
});

const SAMPLES = { arrow: '[data-tool="arrow"]', rect: '[data-tool="rect"]', copy: '[data-action="copy"]', save: '[data-action="save"]' };
const PRESSED_PLAIN = 'color-mix(in srgb, var(--color-text) 16%, transparent)';
// Filled buttons press one step past hover, in the direction of --color-accent-fill-hover's own recipe: light mixes with
// --color-text, dark with #000 (mixing dark's light text would lighten the fill and drop white 12 px text to 4.38:1).
const PRESSED_ACCENT = { light: 'color-mix(in srgb, var(--color-accent-fill) 76%, var(--color-text))', dark: 'color-mix(in srgb, var(--color-accent-fill) 76%, #000)' };

test('#1219 ?state=hover|pressed|focus|disabled draw each button kind; live :hover/:active match', async () => {
  for (const theme of ['light', 'dark']) {
    const t = theme === 'dark' ? '&theme=dark' : '';
    await load(`?theme=${theme}`);
    const defaults = {};
    for (const [key, selector] of Object.entries(SAMPLES)) defaults[key] = (await style(selector, 'background-color')).backgroundColor;
    const want = {
      hover: { arrow: await resolve('background-color', 'var(--color-hover)'), copy: await resolve('background-color', 'var(--color-hover)'),
        rect: await resolve('background-color', 'var(--color-accent-fill-hover)'), save: await resolve('background-color', 'var(--color-accent-fill-hover)') },
      pressed: { arrow: await resolve('background-color', PRESSED_PLAIN), copy: await resolve('background-color', PRESSED_PLAIN),
        rect: await resolve('background-color', PRESSED_ACCENT[theme]), save: await resolve('background-color', PRESSED_ACCENT[theme]) },
      focus: defaults,
    };
    const ring = await resolve('outline-color', 'var(--color-focus-ring)');
    const strip = parse((await style('#annotate-strip', 'background-color')).backgroundColor);
    const canvas = parse(await resolve('background-color', 'var(--color-bg)'));
    for (const state of ['hover', 'pressed', 'focus']) {
      await load(`?state=${state}${t}`);
      for (const [key, selector] of Object.entries(SAMPLES)) {
        const got = await style(selector, 'background-color', 'outline-style', 'outline-width', 'outline-color', 'outline-offset', 'border-radius');
        const label = `${theme} ${state} ${key}`;
        assert.ok(await evalOn(selector, (e, s) => e.classList.contains(`is-${s}`), state), `${label}: class is-${state}`);
        assert.equal(got.backgroundColor, want[state][key], `${label} fill`);
        // The label or glyph stays readable on the state's fill over the strip material. The image is fitted left of the
        // strip, so the strip always sits over the window background (--color-bg).
        const ink = parse(await evalOn(selector, e => getComputedStyle(e).color));
        const ratio = contrast(ink, over(parse(got.backgroundColor), over(strip, canvas)));
        assert.ok(ratio >= (key === 'copy' || key === 'save' ? 4.5 : 3), `${label} contrast ${ratio.toFixed(2)}`);
        assert.equal(got.borderRadius, '6px', `${label} radius`);
        assert.deepEqual(got.rect.width, key === 'copy' || key === 'save' ? 40 : 32, `${label} width`);
        if (state === 'focus') assert.deepEqual([got.outlineStyle, got.outlineWidth, got.outlineColor, got.outlineOffset], ['solid', '2px', ring, '1px'], label);
        else assert.equal(got.outlineStyle, 'none', `${label} outline`);
      }
      const others = await page.$$eval('.annotate-strip button', (buttons, s) => buttons.filter(b => b.classList.contains(`is-${s}`)).length, state);
      assert.equal(others, 4, `${theme} ${state}: exactly the four samples`);
      if (state === 'hover' && theme === 'light') {
        // README: 箭头 32×32 tool at the strip's x, 拷贝 40×26.
        const arrow = await style(SAMPLES.arrow), copy = await style(SAMPLES.copy);
        assert.deepEqual([arrow.rect.width, arrow.rect.height, copy.rect.width, copy.rect.height], [32, 32, 40, 26]);
      }
    }
    await load(`?state=disabled${t}`);
    for (const selector of ['[data-action="undo"]', '[data-action="redo"]', SAMPLES.copy, SAMPLES.save]) {
      const got = await evalOn(selector, e => ({ disabled: e.disabled, opacity: getComputedStyle(e).opacity }));
      assert.deepEqual(got, { disabled: true, opacity: '0.35' }, `${theme} disabled ${selector}`);
    }
    // The live pseudo-classes give the same fills as the drawn states.
    await load(`?theme=${theme}`);
    for (const key of ['arrow', 'save']) {
      await page.hover(SAMPLES[key]);
      assert.equal((await style(SAMPLES[key], 'background-color')).backgroundColor, want.hover[key], `${theme} live :hover ${key}`);
      await page.mouse.down();
      assert.equal((await style(SAMPLES[key], 'background-color')).backgroundColor, want.pressed[key], `${theme} live :active ${key}`);
      await page.mouse.up();
      await page.mouse.move(10, 400);
    }
  }
});

test('#1219 ?busy=copy|save: the pressed button shows a spinner in place; reduced motion stops it', async () => {
  for (const [busy, action, label, enLabel] of [['copy', 'copy', '正在拷贝', 'Copying'], ['save', 'save', '正在存储', 'Saving']]) {
    for (const theme of ['', '&theme=dark']) {
      await load(`?busy=${busy}${theme}`);
      const got = await evalOn(`[data-action="${action}"]`, async b => {
        const s = b.querySelector('.spinner'), cs = s && getComputedStyle(s), r = b.getBoundingClientRect();
        // #1293: the spinner turns, and a turned square's bounding box is larger than the square (12 × √2 ≈ 16.97 px at
        // 45°), so its size is read from layout (border-box, rotation ignored). Its play state and timing are read first
        // (after a pending start settles) so a paused, finite or zero-length spin fails; then the spin is held at 1/8
        // turn so every run reads the same angle, and the box centre (a rotation about the centre keeps it) is compared
        // with the button's.
        const spin = s?.getAnimations().find(a => a.animationName === 'annotate-spin');
        if (spin) await spin.ready;
        const timing = spin?.effect.getComputedTiming();
        const play = spin && { state: spin.playState, infinite: timing.iterations === Infinity, duration: timing.duration };
        spin?.pause();
        if (spin) spin.currentTime = 700 / 8;
        const sr = s?.getBoundingClientRect(), m = s && new DOMMatrix(cs.transform);
        return {
          busy: b.getAttribute('aria-busy'), cls: b.classList.contains('is-busy'), label: b.getAttribute('aria-label'), text: b.textContent.trim(),
          width: r.width, height: r.height, spinner: s && { w: s.offsetWidth, h: s.offsetHeight, cssW: cs.width, cssH: cs.height,
            border: cs.borderTopWidth, right: cs.borderRightColor,
            color: cs.borderTopColor, buttonColor: getComputedStyle(b).color, animation: cs.animationName, duration: cs.animationDuration,
            play, angle: Math.round(Math.atan2(m.b, m.a) * 180 / Math.PI),
            cx: sr.x + sr.width / 2 - (r.x + r.width / 2), cy: sr.y + sr.height / 2 - (r.y + r.height / 2) },
        };
      });
      assert.deepEqual([got.busy, got.cls, got.label, got.text, got.width, got.height], ['true', true, label, '', 40, 26], `${busy}${theme}`);
      assert.ok(got.spinner, `${busy}: .spinner`);
      assert.deepEqual([got.spinner.w, got.spinner.h, got.spinner.cssW, got.spinner.cssH, got.spinner.color],
        [12, 12, '12px', '12px', got.spinner.buttonColor], `${busy}${theme}: 12 × 12 spinner, read without its rotation`);
      // Chromium snaps a 1.5 px border to whole device pixels at scale 1 (computed 1px), so the declared width is asserted.
      assert.match(html, /\.spinner \{ width: 12px; height: 12px; border-radius: 50%; border: 1\.5px solid currentColor; border-right-color: transparent;/);
      assert.match(got.spinner.right, /rgba\(0, 0, 0, 0\)|transparent/);
      assert.equal(got.spinner.animation, 'annotate-spin');
      assert.equal(got.spinner.duration, '0.7s');
      assert.deepEqual(got.spinner.play, { state: 'running', infinite: true, duration: 700 }, `${busy}${theme}: the spinner runs without end`);
      assert.equal(got.spinner.angle, 45, `${busy}${theme}: the spinner turns (held at 1/8 turn)`);
      assert.ok(Math.abs(got.spinner.cx) <= 0.5 && Math.abs(got.spinner.cy) <= 0.5, `${busy}: spinner centred`);
      const idle = await page.$$eval('.annotate-strip .text-button', (b, a) => b.filter(x => x.dataset.action !== a && (x.getAttribute('aria-busy') || x.disabled)).length, action);
      assert.equal(idle, 0, `${busy}: other buttons keep their look (input is dropped, not disabled)`);
    }
    await load(`?busy=${busy}&motion=reduced`);
    assert.equal(await evalOn(`[data-action="${action}"] .spinner`, s => getComputedStyle(s).animationName), 'none', `${busy} reduced motion`);
    await load(`?busy=${busy}&lang=en`);
    assert.equal(await evalOn(`[data-action="${action}"]`, b => b.getAttribute('aria-label')), enLabel);
  }
  assert.match(html, /@media \(prefers-reduced-motion: reduce\) \{[^}]*\.spinner \{ animation: none; \}/);
  assert.match(html, /@keyframes annotate-spin \{ to \{ transform: rotate\(360deg\); \} \}/);
});

async function hudFacts() {
  const facts = await page.evaluate(() => {
    const h = document.querySelector('#result-hud');
    if (!h) return null;
    const s = getComputedStyle(h), r = h.getBoundingClientRect(), body = document.body.getBoundingClientRect();
    const strip = document.querySelector('#annotate-strip').getBoundingClientRect();
    const part = sel => { const e = h.querySelector(sel); if (!e || !e.checkVisibility()) return null; const c = getComputedStyle(e);
      return { text: e.textContent, color: c.color, size: c.fontSize, weight: c.fontWeight, title: e.title, full: e.dataset.fullName,
        scroll: e.scrollWidth, client: e.clientWidth, tab: e.tabIndex, w: e.getBoundingClientRect().width, h: e.getBoundingClientRect().height }; };
    return {
      visible: h.checkVisibility(), kind: h.dataset.kind, role: h.getAttribute('role'), label: h.getAttribute('aria-label'), tabindex: h.getAttribute('tabindex'),
      rect: { x: r.x, y: r.y, width: r.width, height: r.height }, body: { width: body.width, height: body.height },
      strip: { x: strip.x, y: strip.y, width: strip.width, height: strip.height },
      radius: s.borderRadius, background: s.backgroundColor, backdrop: s.backdropFilter, shadow: s.boxShadow, border: [s.borderTopStyle, s.borderTopWidth, s.borderTopColor],
      pointer: s.pointerEvents, check: part('.hud-check'), title: part('.hud-title'), name: part('.hud-name'), finder: part('.hud-finder'),
      focusables: [...h.querySelectorAll('button, [tabindex], a, input')].filter(e => e.tabIndex >= 0 && e.checkVisibility()).map(e => e.className),
    };
  });
  assert.ok(facts, 'missing #result-hud');
  return facts;
}

function assertCentred(f, label) {
  const cx = f.rect.x + f.rect.width / 2, cy = f.rect.y + f.rect.height / 2;
  assert.ok(Math.abs(cx - (f.body.width - 64) / 2) <= 0.5, `${label}: x centre ${cx} vs ${(f.body.width - 64) / 2}`);
  assert.ok(Math.abs(cy - f.body.height / 2) <= 0.5, `${label}: y centre ${cy} vs ${f.body.height / 2}`);
  assert.equal(intersects(f.rect, f.strip), false, `${label}: HUD covers the strip`);
  assert.ok(f.rect.x >= 16 && f.rect.x + f.rect.width <= f.body.width - 64 - 16 + 0.5, `${label}: HUD inside the image area margins`);
}

async function assertMaterial(f, label) {
  assert.equal(f.radius, await resolve('border-radius', 'var(--radius-popover)'), `${label} radius`);
  assert.equal(f.background, await resolve('background-color', 'color-mix(in srgb, var(--color-panel) 72%, transparent)'), `${label} background`);
  assert.equal(f.backdrop, 'blur(20px) saturate(1.6)', `${label} backdrop`);
  assert.equal(f.shadow, await resolve('box-shadow', 'var(--shadow-soft)'), `${label} shadow`);
  // Text over the 72% material, worst case on a white or a black image.
  for (const [part, min] of [['title', 4.5], ['name', 4.5], ['check', 3]]) {
    if (!f[part]) continue;
    for (const backdrop of [[1, 1, 1, 1], [0, 0, 0, 1]]) {
      const ratio = contrast(parse(f[part].color), over(parse(f.background), backdrop));
      assert.ok(ratio >= min, `${label} ${part} contrast ${ratio.toFixed(2)} on ${backdrop[0] ? 'white' : 'black'}`);
    }
  }
}

test('#1219 ?hud=copied: 已拷贝 HUD centred in the image area, click-through, 148×148', async () => {
  for (const [theme, lang, text] of [['', '', '已拷贝'], ['&theme=dark', '', '已拷贝'], ['', '&lang=en', 'Copied']]) {
    await load(`?hud=copied${theme}${lang}`);
    const f = await hudFacts(), label = `copied${theme}${lang}`;
    assert.deepEqual([f.visible, f.kind, f.role, f.tabindex], [true, 'copied', 'status', null], label);
    assert.deepEqual([f.rect.width, f.rect.height], [148, 148], `${label} size`);
    assert.deepEqual([f.rect.x, f.rect.y], [534, 326], `${label} origin`);
    assertCentred(f, label);
    await assertMaterial(f, label);
    assert.equal(f.pointer, 'none', `${label}: the copy HUD takes no clicks`);
    assert.deepEqual([f.title.text, f.title.size, f.title.weight], [text, '14px', '500']);
    assert.deepEqual([f.check.w, f.check.h], [44, 44]);
    assert.equal(f.name, null);
    assert.equal(f.finder, null);
    assert.deepEqual(f.focusables, []);
    assert.equal(f.label, text);
  }
});

test('#1219 ?hud=saved (and ?saved=1): 已存储为, the file name and 在访达中显示, centred; only the button takes focus', async () => {
  for (const [query, title, finder] of [['?hud=saved', '已存储为', '在访达中显示'], ['?saved=1', '已存储为', '在访达中显示'],
    ['?hud=saved&theme=dark', '已存储为', '在访达中显示'], ['?hud=saved&lang=en', 'Saved as', 'Show in Finder']]) {
    await load(query);
    const f = await hudFacts();
    assert.deepEqual([f.visible, f.kind, f.role, f.tabindex], [true, 'saved', 'status', null], query);
    assertCentred(f, query);
    await assertMaterial(f, query);
    assert.equal(f.pointer, 'auto', `${query}: the save HUD takes clicks`);
    assert.ok(f.rect.width >= 148 && f.rect.width <= 360, `${query}: width ${f.rect.width}`);
    assert.deepEqual([f.title.text, f.title.size, f.title.weight], [title, '14px', '500'], query);
    assert.deepEqual([f.name.text, f.name.size, f.name.full], ['DSC_0342-annotated.jpg', '12px', 'DSC_0342-annotated.jpg'], query);
    assert.equal(f.finder.text, finder);
    assert.equal(f.finder.h, 24);
    assert.deepEqual(f.focusables, ['btn hud-finder'], `${query}: only 在访达中显示 is a Tab stop`);
    assert.equal(f.label, `${title} DSC_0342-annotated.jpg`);
  }
});

test('#1219 long file name: middle ellipsis inside the HUD, full name kept; small window keeps the strip clear', async () => {
  for (const [query, width, height] of [['?hud=saved&name=long', 1280, 800], ['?hud=saved&name=long&window=small', 440, 360],
    ['?hud=saved&name=long&window=small&theme=dark', 440, 360], ['?hud=copied&window=small', 440, 360]]) {
    await load(query);
    const f = await hudFacts();
    assert.deepEqual([f.body.width, f.body.height], [width, height], `${query} window`);
    assertCentred(f, query);
    if (f.kind === 'copied') continue;
    assert.ok(f.rect.width <= Math.min(360, width - 64 - 32) + 0.5, `${query}: HUD width ${f.rect.width}`);
    assert.equal(f.name.full, LONG);
    assert.equal(f.name.title, LONG);
    assert.equal(f.label, `已存储为 ${LONG}`);
    assert.ok(f.name.scroll <= f.name.client, `${query}: name clipped (${f.name.scroll} > ${f.name.client})`);
    const [head, tail] = f.name.text.split('…');
    assert.ok(tail !== undefined && head.length > 0 && tail.length > 0, `${query}: middle ellipsis in ${f.name.text}`);
    assert.ok(LONG.startsWith(head) && LONG.endsWith(tail), `${query}: ${f.name.text}`);
    assert.ok(tail.endsWith('-annotated.jpg'), `${query}: the end of the name stays readable`);
  }
  // The small window refits the image to the area left of the strip.
  await load('?window=small');
  const image = await style('#annotate-image');
  assert.ok(image.rect.x + image.rect.width <= 440 - 64 - 16 + 0.5 && image.rect.y >= 16 - 0.5, 'small window image fit');
});

test('#1219 reduced transparency and increased contrast', async () => {
  for (const theme of ['', '&theme=dark']) {
    for (const hud of ['copied', 'saved']) {
      await load(`?hud=${hud}&transparency=reduced${theme}`);
      let f = await hudFacts();
      assert.equal(f.background, await resolve('background-color', 'var(--color-panel)'), `${hud}${theme} reduced transparency: opaque`);
      assert.equal(f.backdrop, 'none');
      await load(`?hud=${hud}&contrast=more${theme}`);
      f = await hudFacts();
      assert.equal(f.background, await resolve('background-color', 'var(--color-panel)'), `${hud}${theme} contrast: opaque`);
      assert.deepEqual(f.border, ['solid', '1px', await resolve('border-top-color', 'var(--color-control-border)')], `${hud}${theme} contrast border`);
      if (hud === 'copied') assert.deepEqual([f.rect.width, f.rect.height], [148, 148], 'border inside the 148 box');
    }
    for (const state of ['hover', 'pressed']) {
      await load(`?state=${state}&contrast=more${theme}`);
      const ring = await resolve('box-shadow', 'inset 0 0 0 1px var(--color-control-border)');
      for (const selector of Object.values(SAMPLES)) {
        assert.equal((await style(selector, 'box-shadow')).boxShadow, ring, `${state}${theme} contrast ${selector}`);
      }
    }
  }
  assert.match(html, /@media \(prefers-reduced-transparency: reduce\) \{[^}]*\.result-hud/);
  assert.match(html, /@media \(prefers-contrast: more\) \{[^}]*\.result-hud/);
});

// Fix round 1 (F3, delegator decision): only while the label reads 存储… / Save… the save button is 44 px wide (strip inner
// width 48 minus 2 px per side); everything else keeps its size.
test('#1219 ?panel=1: 「存储…」 / 「Save…」 in the 44 px button at 12 px, never clipped', async () => {
  for (const [query, text, title] of [['?panel=1', '存储…', '存储… ⌘S'], ['?panel=1&theme=dark', '存储…', '存储… ⌘S'], ['?panel=1&lang=en', 'Save…', 'Save… ⌘S']]) {
    await load(query);
    const got = await evalOn('[data-action="save"]', b => {
      const c = getComputedStyle(b), range = document.createRange();
      range.selectNodeContents(b);
      return { text: b.textContent, title: b.title, width: b.getBoundingClientRect().width, size: c.fontSize, white: c.whiteSpace,
        overflow: c.overflowX, textOverflow: c.textOverflow, letter: c.letterSpacing, ink: range.getBoundingClientRect().width, height: range.getBoundingClientRect().height };
    });
    assert.deepEqual([got.text, got.title, got.width, got.size, got.white, got.overflow, got.textOverflow, got.letter],
      [text, title, 44, '12px', 'nowrap', 'visible', 'clip', 'normal'], query);
    if (process.platform === 'darwin') assert.ok(got.ink <= 44 - 4, `${query}: ${text} measures ${got.ink} px, wants 2 px per side in 44`);
  }
  await load('?lang=en');
  assert.deepEqual(await page.$$eval('.annotate-strip .text-button', b => b.map(x => [x.textContent, x.title])),
    [['Copy', 'Copy ⌘C'], ['Save', 'Save ⌘S'], ['Done', 'Done Esc']]);
});

test('#1219 the header comment and the README 39 row list every new sub-case', () => {
  const comment = html.match(/<!--([\s\S]*?)-->/)[1];
  const row = readme.split('\n').find(line => line.startsWith('| `annotate.html`'));
  for (const token of ['?hud=copied', '?hud=saved', '?busy=copy', '?busy=save', '?panel=1', '?state=hover', '?state=pressed', '?state=focus',
    '?state=disabled', '?name=long', '?window=small', '?lang=en', '?motion=reduced', '?transparency=reduced', '?contrast=more', '1.2 s', '3 s', '0.3 s']) {
    assert.ok(comment.includes(token), `header comment lacks ${token}`);
    if (token.startsWith('?')) assert.ok(row.includes(token), `README 39 row lacks ${token}`);
  }
  assert.ok(comment.includes('.save-confirmation') && /Export|导出/.test(comment), 'header says who still uses .save-confirmation');
});

// ---- Fix round 1 (#1219 audit r1: F1 F2 F3 M1 M2 M3) ----

test('#1219 fix1 F3: the 44 px save button only under 存储…; strip, reserve, height and other buttons unchanged', async () => {
  for (const query of ['?panel=1', '?panel=1&lang=en', '?busy=save&panel=1', '?panel=1&theme=dark', '?state=hover&panel=1']) {
    await load(query);
    const got = await page.evaluate(() => {
      const r = s => document.querySelector(s).getBoundingClientRect();
      const save = r('[data-action="save"]'), strip = r('#annotate-strip'), copy = r('[data-action="copy"]'), done = r('[data-action="done"]');
      return { save: [save.width, save.height, save.x + save.width / 2], strip: [strip.width, strip.x + strip.width / 2],
        copy: [copy.width, copy.height], done: [done.width, done.height], tools: [...document.querySelectorAll('.tool')].map(t => t.getBoundingClientRect().width),
        font: getComputedStyle(document.querySelector('[data-action="save"]')).fontSize, scroll: document.querySelector('#annotate-strip').scrollWidth,
        client: document.querySelector('#annotate-strip').clientWidth };
    });
    assert.deepEqual([got.save[0], got.save[1], got.save[2]], [44, 26, got.strip[1]], `${query}: save 44×26, centred in the strip`);
    assert.deepEqual([got.strip[0], got.copy, got.done, got.font], [48, [40, 26], [40, 26], '12px'], `${query}: strip and other buttons`);
    assert.ok(got.tools.every(w => w === 32), `${query}: tools stay 32`);
    assert.ok(got.scroll <= got.client, `${query}: the wider button does not make the strip scroll sideways`);
    if (query.includes('busy')) assert.ok(await evalOn('[data-action="save"]', b => !!b.querySelector('.spinner')), 'busy keeps the spinner');
  }
  for (const query of ['', '?busy=save', '?state=pressed', '?lang=en']) {
    await load(query);
    assert.equal((await style('[data-action="save"]')).rect.width, 40, `${query || 'bare'}: 存储 stays 40`);
  }
});

test('#1219 fix1 F1: every page 39 geometry row names a selector that is visible under its query', async () => {
  const rows = readme.split('\n').filter(line => line.startsWith('| 39 '));
  assert.ok(rows.length >= 8, 'page 39 geometry rows');
  let query = '', checked = 0;
  for (const row of rows) {
    const [where, element] = row.split('|').slice(1, 3).map(c => c.trim());
    if (where.includes('两种外观')) continue;
    const q = where.match(/`(\?[^`]*)`/);
    if (q) query = q[1]; else if (where.includes('`annotate.html`')) query = '';
    const selectors = [...element.matchAll(/`([^`]+)`/g)].map(m => m[1]).filter(t => /^[.#\[]/.test(t));
    if (!selectors.length) continue;
    await load(query);
    for (const selector of selectors) {
      const visible = await page.evaluate(s => document.querySelector(s)?.checkVisibility() ?? null, selector);
      assert.equal(visible, true, `README row "${where}" → ${selector} not visible under ${query || 'the bare page'}`);
      checked++;
    }
  }
  assert.ok(checked >= 8, `checked ${checked} selectors`);
  const saved = rows.find(r => r.includes('`?saved=1`'));
  assert.ok(saved && saved.includes('#result-hud'), 'the ?saved=1 row names the save HUD');
});

test('#1219 fix1 F2 M1 F3: the leaving exception, the pressed-fill exception and the 44 px rule are written down', () => {
  const comment = html.match(/<!--([\s\S]*?)-->/)[1];
  const row = readme.split('\n').find(line => line.startsWith('| `annotate.html`'));
  // F2 (decision 3): saving while leaving shows the same save HUD over the viewer, 3 s, held while hovered or focused.
  assert.match(comment, /sav\w* while leaving[^.]*same 存储 HUD[^.]*over the viewer/i, 'header: leaving exception');
  assert.match(row, /离开[^。]*存储[^。]*查看器上[^。]*同一个存储 HUD/, 'README row: leaving exception');
  // M1: the pressed recipes as an explicit exception with the native values per theme.
  const section = readme.slice(readme.indexOf('按下填充例外'));
  assert.ok(readme.includes('按下填充例外'), 'README pressed-fill exception section');
  for (const token of ['16%', '76%', '#000', '--color-text', '--color-accent-fill', '浅色', '深色', '4.38']) assert.ok(section.slice(0, 1500).includes(token), `exception lacks ${token}`);
  // F3: the 44 px rule.
  assert.ok(comment.includes('44 px') && row.includes('44'), 'the 44 px Save… width is documented');
});

async function boundary(selector, surfaceSelector) {
  const f = await page.evaluate(({ selector, surfaceSelector }) => {
    const e = document.querySelector(selector), s = document.querySelector(surfaceSelector), c = getComputedStyle(e);
    return { border: c.borderTopColor, width: c.borderTopWidth, style: c.borderTopStyle, fill: c.backgroundColor,
      surface: getComputedStyle(s).backgroundColor, visible: e.checkVisibility() };
  }, { selector, surfaceSelector });
  assert.ok(f.visible, `${selector} visible`);
  const canvas = parse(await resolve('background-color', 'var(--color-bg)'));
  const surface = over(parse(f.surface), canvas), fill = over(parse(f.fill), surface), edge = parse(f.border);
  return { ...f, inner: contrast(over(edge, fill), fill), outer: contrast(over(edge, surface), surface) };
}

test('#1219 fix1 M2: under increased contrast bordered controls have a 3:1 boundary (query and real media)', async () => {
  const cases = [['?hud=saved', '.hud-finder', '#result-hud'], ['?sheet=unsaved', '.sheet .actions .btn:not(.primary)', '.sheet']];
  for (const theme of ['', '&theme=dark']) {
    for (const [query, selector, surface] of cases) {
      await load(`${query}&contrast=more${theme}`);
      let b = await boundary(selector, surface);
      assert.ok(b.style === 'solid' && b.width === '1px' && b.inner >= 3 && b.outer >= 3, `${query}${theme} ?contrast=more ${selector}: ${b.inner.toFixed(2)} / ${b.outer.toFixed(2)}`);
      await page.emulateMedia({ contrast: 'more' });
      await load(`${query}${theme}`);
      b = await boundary(selector, surface);
      await page.emulateMedia({ contrast: null });
      assert.ok(b.style === 'solid' && b.width === '1px' && b.inner >= 3 && b.outer >= 3, `${query}${theme} prefers-contrast ${selector}: ${b.inner.toFixed(2)} / ${b.outer.toFixed(2)}`);
      await page.emulateMedia({ contrast: 'more' }); // the HUD border is read under the media query too (applies live)
      const hud = query === '?hud=saved' ? await hudFacts() : null;
      if (hud) assert.deepEqual(hud.border.slice(0, 2), ['solid', '1px'], 'prefers-contrast HUD border');
      await page.emulateMedia({ contrast: null });
    }
  }
});

test('#1219 fix1 M3: the save HUD is at least 148 wide with a short file name', async () => {
  for (const query of ['?hud=saved&name=short', '?hud=saved&name=short&theme=dark', '?hud=saved&name=short&window=small']) {
    await load(query);
    const f = await hudFacts();
    assert.equal(f.name.text, 'a-annotated.png', query);
    assert.ok(f.rect.width >= 148, `${query}: width ${f.rect.width}`);
    assertCentred(f, query);
    assert.equal(await evalOn('#result-hud', e => getComputedStyle(e).minWidth), '148px');
  }
  const comment = html.match(/<!--([\s\S]*?)-->/)[1];
  assert.ok(comment.includes('?name=short') && readme.includes('?name=short'), '?name=short documented');
});
