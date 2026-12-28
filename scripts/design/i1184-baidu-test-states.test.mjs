// #1184 (spec #1183, EXT-04, P7-12): state 35 draws every Baidu OCR Test state in Settings › 文字识别.
// The page keeps the case table and the render function between `// ocr-test:start` and `// ocr-test:end`;
// this test evaluates that block and checks the cases, the exact #1183 copy and the saved-keys row order.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { chromium } from 'playwright';
import http from 'node:http';
import path from 'node:path';

const page = readFileSync(new URL('../../design/prototypes/picsee-browser/states/settings.html', import.meta.url), 'utf8');
const block = page.match(/\/\/ ocr-test:start\n([\s\S]*?)\/\/ ocr-test:end/)?.[1] ?? '';

function load() {
  assert.ok(block, 'settings.html has no // ocr-test:start … // ocr-test:end block');
  return new Function(`${block}\nreturn { OCR_TEST, ocrTestForm };`)();
}

// #1183 copy table, word for word. ✓/⚠ are drawn by the view and are not part of these strings.
const RESULTS = {
  ok: ['ok', '测试成功，百度已返回文字识别结果。', 'Test passed: Baidu returned a text recognition result.'],
  auth: ['bad', '身份验证未通过，请检查 API Key 和 Secret Key。', 'Authentication failed. Check the API Key and Secret Key.'],
  permission: ['bad', '没有文字识别权限，请到百度智能云控制台检查应用是否已开通「通用文字识别」。',
    'No permission. Check that “General Text Recognition” is enabled in the Baidu AI Cloud console.'],
  quota: ['bad', '调用额度已达上限，请到百度智能云控制台检查。', 'Quota limit reached. Check the Baidu AI Cloud console.'],
  rate: ['bad', '请求过于频繁，请稍后重试。', 'Too many requests. Try again in a moment.'],
  unreachable: ['bad', '无法连接到百度服务，请检查网络或稍后重试。', 'Can’t reach Baidu’s service. Check the network or try again.'],
  offline: ['bad', '无法联网，请检查网络后重试。', "Can't connect to the internet. Check the network and try again."],
  unknown: ['bad', '测试未通过。', 'Test failed.'],
  cloudoff: ['bad', '云识别已关闭，没有发送。', 'Cloud Recognition is off. Nothing was sent.'],
};
const TEXT = {
  test: ['测试', 'Test'], cancel: ['取消', 'Cancel'], testing: ['正在测试…', 'Testing…'],
  hint: ['填写并保存 API Key 和 Secret Key 后可测试。', 'Save the API Key and Secret Key to test.'],
};
const CASES = ['saved', 'testing', ...Object.keys(RESULTS)];
const LANGS = [['zh', 0], ['en', 1]];
const count = (hay, needle) => hay.split(needle).length - 1;
const visible = html => html.replace(/<[^>]+>/g, '');

test('issue 1184 case table holds exactly the #1183 cases and copy, without ✓ or ⚠', () => {
  const { OCR_TEST } = load();
  assert.deepEqual(Object.keys(OCR_TEST.results).sort(), Object.keys(RESULTS).sort());
  for (const [name, want] of Object.entries(RESULTS)) assert.deepEqual(OCR_TEST.results[name], want, name);
  for (const [name, want] of Object.entries(TEXT)) assert.deepEqual(OCR_TEST.text[name], want, name);
  for (const s of [...Object.values(RESULTS).flatMap(r => r.slice(1)), ...Object.values(TEXT).flat()]) {
    if (s === '测试' || s === 'Test') continue; // substrings of other strings; checked through OCR_TEST.text above
    assert.equal(count(block, s), 1, `${JSON.stringify(s)} appears ${count(block, s)} times in the case table`);
  }
  for (const s of [...Object.values(OCR_TEST.results).flat(), ...Object.values(OCR_TEST.text).flat()]) {
    assert.doesNotMatch(s, /[✓⚠]/, `message string carries a status glyph: ${s}`);
  }
});

test('issue 1184 every case renders its Test control and result line in both languages', () => {
  const { ocrTestForm } = load();
  for (const [lang, i] of LANGS) {
    for (const name of CASES) {
      const html = ocrTestForm(name, lang);
      const text = visible(html);
      const remove = text.indexOf('移除访问密钥');
      assert.ok(remove > 0, `${name}/${lang}: no 移除访问密钥 on the saved-keys row`);
      assert.doesNotMatch(html, /保存到钥匙串|placeholder="API Key"/, `${name}/${lang}: key entry fields drawn with saved keys`);
      const button = name === 'testing' ? TEXT.cancel[i] : TEXT.test[i];
      const before = text.slice(0, remove);
      assert.ok(before.includes(button), `${name}/${lang}: ${button} is not left of 移除访问密钥`);
      assert.doesNotMatch(html, /<button[^>]*disabled[^>]*>(测试|Test|取消|Cancel)</, `${name}/${lang}: Test drawn disabled`);
      assert.ok(!text.includes(TEXT.hint[i]), `${name}/${lang}: no-keys hint shown with saved keys`);
      const keysEnd = html.indexOf('data-ocr-keys-end');
      const result = html.indexOf('data-ocr-result');
      if (name === 'saved') {
        assert.equal(result, -1, `saved/${lang}: a result line is drawn`);
      } else if (name === 'testing') {
        assert.ok(result > keysEnd && keysEnd > 0, `testing/${lang}: result line not below the keys row`);
        assert.match(html, /class="spin"/, `testing/${lang}: no spinner`);
        assert.ok(text.includes(TEXT.testing[i]), `testing/${lang}: no ${TEXT.testing[i]}`);
      } else {
        const [kind, ...msg] = RESULTS[name];
        assert.ok(result > keysEnd && keysEnd > 0, `${name}/${lang}: result line not below the keys row`);
        assert.ok(text.includes(`${kind === 'ok' ? '✓' : '⚠'} ${msg[i]}`), `${name}/${lang}: result line ${JSON.stringify(text)}`);
        assert.match(html, new RegExp(`tbl-status ${kind}`), `${name}/${lang}: status rendering class`);
        assert.ok(!text.includes(msg[1 - i]), `${name}/${lang}: other language's message shown`);
        assert.ok(!text.includes(TEXT.testing[i]), `${name}/${lang}: still testing`);
      }
    }
  }
});

test('issue 1184 without saved keys Test is disabled with the hint', () => {
  const { ocrTestForm } = load();
  for (const [lang, i] of LANGS) {
    for (const name of [null, '', 'default', 'nonsense']) {
      const html = ocrTestForm(name, lang);
      assert.match(html, /保存到钥匙串/, `${name}/${lang}: no key entry`);
      assert.doesNotMatch(html, /移除访问密钥/, `${name}/${lang}: remove drawn without keys`);
      assert.match(html, new RegExp(`<button[^>]*disabled[^>]*>${TEXT.test[i]}<`), `${name}/${lang}: Test not drawn disabled`);
      assert.ok(visible(html).includes(TEXT.hint[i]), `${name}/${lang}: no hint`);
      assert.doesNotMatch(html, /data-ocr-result/, `${name}/${lang}: result line without keys`);
    }
  }
});

test('issue 1184 has no consent case and the page lists the new cases', () => {
  const { OCR_TEST, ocrTestForm } = load();
  assert.ok(!('consent' in OCR_TEST.results));
  assert.doesNotMatch(block, /consent|同意/i);
  for (const name of CASES) assert.doesNotMatch(ocrTestForm(name, 'zh') + ocrTestForm(name, 'en'), /同意|agree/i, name);
  const header = page.match(/<!--([\s\S]*?)-->/)[1];
  const at = header.indexOf('scroll=ocr&case=');
  assert.ok(at > 0, 'comment block lacks ?section=capture&scroll=ocr&case=');
  const ocrPart = header.slice(at, header.indexOf('Table Recognition', at));
  for (const name of CASES) assert.match(ocrPart, new RegExp(`\\b${name}\\b`), `comment block lacks ${name}`);
  assert.match(ocrPart, /lang=en/);
  const readme = readFileSync(new URL('../../design/prototypes/picsee-browser/states/README.md', import.meta.url), 'utf8');
  const row = readme.split('\n').find(l => l.startsWith('| `settings.html`（35 设置 · B）')) ?? '';
  const rowPart = row.slice(Math.max(0, row.indexOf('scroll=ocr&case=')));
  assert.ok(row.includes('scroll=ocr&case='), 'README 35 row lacks scroll=ocr&case=');
  for (const name of CASES) assert.match(rowPart, new RegExp(`\\b${name}\\b`), `README 35 row lacks ${name}`);
  assert.match(rowPart, /lang=en/);
});

test('issue 1250 Capture cloud states have stable selectors, copy and fit in both themes and languages', async () => {
  const root = path.resolve('design/prototypes/picsee-browser/states');
  const server = http.createServer((request, response) => {
    const file = path.resolve(root, '.' + new URL(request.url, 'http://localhost').pathname);
    if (!file.startsWith(root + path.sep)) { response.writeHead(404).end(); return; }
    try { response.end(readFileSync(file)); } catch { response.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const browser = await chromium.launch();
  const view = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const cases = [
    ['?kind=working', '#notice-working', '正在识别文字…', 'Recognising text…'],
    ['?kind=text&reason=quota', '#notice-text', '百度额度已用完', 'Baidu quota used up'],
    ['?kind=text&reason=key', '#notice-text', '百度密钥无效', 'Baidu keys not valid'],
    ['?kind=text&reason=offline', '#notice-text', '没有网络', 'No network'],
    ['?kind=text&reason=timeout', '#notice-text', '百度响应超时', 'Baidu timed out'],
    ['?kind=text&reason=failed', '#notice-text', '百度识别失败', 'Baidu failed'],
    ['?kind=text&copied=0&engine=cloud', '#notice-text', '未拷贝', 'Not copied'],
    ['?kind=ask', '#capture-consent', '截图也用百度识别文字？', 'Use Baidu for Captures too?'],
  ];
  try {
    for (const theme of ['', '&theme=dark']) for (const lang of ['', '&lang=en']) {
      for (const [query, selector, zh, en] of cases) {
        await view.goto(`${origin}/capture-thumbnail.html${query}${theme}${lang}`);
        const state = await view.evaluate(selector => {
          const e = document.querySelector(selector);
          if (!e) return null;
          const r = e.getBoundingClientRect();
          return { text: e.textContent, visible: e.checkVisibility(), right: innerWidth - r.right,
            bottom: innerHeight - r.bottom, width: r.width, scroll: e.scrollWidth };
        }, selector);
        assert.ok(state?.visible, `${query}${theme}${lang}: ${selector} missing`);
        assert.ok(state.text.includes(lang ? en : zh), `${query}${theme}${lang}: copy`);
        assert.ok(state.scroll <= state.width + 1, `${query}${theme}${lang}: clipped`);
        if (selector.startsWith('#notice')) {
          assert.equal(state.right, 20, `${query}${theme}${lang}: right`);
          assert.equal(state.bottom, 20, `${query}${theme}${lang}: bottom`);
        }
      }
      await view.goto(`${origin}/capture-thumbnail.html?kind=text&reason=quota&copied=0&panel=1${theme}${lang}`);
      assert.equal(await view.locator('#panel').isVisible(), true);
      assert.equal(await view.locator('#panel .engine').isVisible(), true);
      assert.equal(await view.locator('#panel [data-reason]').isVisible(), true);
      assert.equal(await view.locator('#panel .icon-only').isVisible(), true);
      await view.goto(`${origin}/settings.html?section=capture&scroll=ocr&capture=local${theme}${lang}`);
      assert.equal(await view.locator('[data-capture-local]').isVisible(), true);
      assert.ok((await view.locator('[data-capture-local]').textContent()).includes(lang ? 'Allow Upload…' : '允许上传…'));
      await view.goto(`${origin}/settings.html?section=capture&scroll=ocr&case=consent${theme}${lang}`);
      assert.equal(await view.locator('#cloud-consent').isVisible(), true);
      assert.ok((await view.locator('#cloud-consent-copy').textContent()).includes(lang ? 'Capture Bar' : '截图工具条'));
      assert.equal(await view.locator('#cloud-consent [data-default]').count(), 1);
    }
  } finally {
    await view.close(); await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
});

test('issue 1250 longest labels, dialog copy, focus rings and contrast fit their real frames', async () => {
  const root = path.resolve('design/prototypes/picsee-browser/states');
  const server = http.createServer((request, response) => {
    try { response.end(readFileSync(path.join(root, new URL(request.url, 'http://localhost').pathname))); }
    catch { response.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const browser = await chromium.launch();
  const view = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const metrics = selectors => view.evaluate(selectors => selectors.map(selector => {
    const e = document.querySelector(selector), r = e.getBoundingClientRect(), s = getComputedStyle(e);
    return { selector, x: r.x, y: r.y, right: r.right, bottom: r.bottom, width: r.width,
      height: r.height, scrollWidth: e.scrollWidth, scrollHeight: e.scrollHeight,
      fontSize: s.fontSize, color: s.color, background: s.backgroundColor, text: e.textContent.trim() };
  }), selectors);
  const rgb = value => [...value.matchAll(/[\d.]+/g)].slice(0, 3).map(m => Number(m[0]) / 255);
  const luminance = value => rgb(value).map(v => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4)
    .reduce((sum, v, i) => sum + v * [.2126, .7152, .0722][i], 0);
  const ratio = (a, b) => { const x = luminance(a), y = luminance(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
  try {
    for (const theme of ['light', 'dark']) for (const lang of ['zh', 'en']) {
      await view.goto(`${origin}/capture-thumbnail.html?kind=text&reason=quota&copied=0&theme=${theme}&lang=${lang}`);
      const [notice, result, engine, reason] = await metrics(['#notice-text', '#notice-result', '#notice-text .engine', '#notice-text [data-reason]']);
      assert.ok(notice.width <= 1240 && notice.right === 1260 && notice.bottom === 780);
      assert.ok(result.right < engine.x && engine.right < reason.x, `${theme}/${lang}: reason pushes engine`);
      assert.ok(reason.right < notice.right && result.scrollWidth <= result.width + 1, `${theme}/${lang}: notice clips`);
      assert.ok(ratio(notice.color, notice.background) >= 4.5, `${theme}/${lang}: notice contrast`);
      assert.equal(notice.fontSize, '12px');
      await view.goto(`${origin}/capture-thumbnail.html?kind=text&reason=quota&panel=1&theme=${theme}&lang=${lang}`);
      const [panel, panelEngine, panelReason, close] = await metrics(['#panel', '#panel .engine', '#panel [data-reason]', '#panel .icon-only']);
      assert.ok(panelEngine.right <= panel.right && panelReason.right <= panel.right && close.right <= panel.right);
      assert.ok(close.bottom <= panel.bottom && panelReason.bottom <= panel.bottom);
      assert.ok(ratio(panel.color, panel.background) >= 4.5, `${theme}/${lang}: panel contrast`);
      await view.goto(`${origin}/capture-thumbnail.html?kind=ask&theme=${theme}&lang=${lang}`);
      const [dialog, copy, agree, local] = await metrics(['#capture-consent', '#capture-consent-copy', '#capture-agree', '#capture-local-only']);
      assert.ok(copy.scrollHeight <= copy.height + 1 && copy.right <= dialog.right && agree.right <= dialog.right && local.right < agree.x);
      assert.equal(copy.fontSize, '13px');
      assert.ok(ratio(copy.color, dialog.background) >= 4.5, `${theme}/${lang}: ask contrast`);
      await view.locator('#capture-agree').focus();
      assert.equal(await view.locator('#capture-agree').evaluate(e => getComputedStyle(e).outlineWidth), '2px');
      await view.goto(`${origin}/settings.html?section=capture&scroll=ocr&capture=local&theme=${theme}&lang=${lang}`);
      const [row, label, button] = await metrics(['[data-capture-local]', '[data-capture-local] > span', '[data-capture-local] .btn']);
      assert.ok(label.width <= row.width && label.right <= row.right && button.right <= row.right && button.bottom <= row.bottom);
      assert.ok(button.y >= label.bottom || button.x >= label.right + 7, `${theme}/${lang}: row overlaps`);
      assert.equal(label.scrollWidth <= label.width + 1, true, `${theme}/${lang}: row label clips`);
      assert.equal(label.fontSize, '13px');
      await view.locator('[data-capture-local] .btn').focus();
      assert.equal(await view.locator('[data-capture-local] .btn').evaluate(e => getComputedStyle(e).outlineWidth), '2px');
      await view.goto(`${origin}/settings.html?section=capture&scroll=ocr&case=consent&theme=${theme}&lang=${lang}`);
      const [settingsDialog, settingsCopy] = await metrics(['#cloud-consent', '#cloud-consent-copy']);
      assert.ok(settingsCopy.scrollHeight <= settingsCopy.height + 1 && settingsCopy.right <= settingsDialog.right);
      assert.equal(settingsCopy.fontSize, '13px');
      assert.ok(ratio(settingsCopy.color, settingsDialog.background) >= 4.5, `${theme}/${lang}: settings consent contrast`);
      await view.locator('#cloud-consent-turn-on').focus();
      assert.equal(await view.locator('#cloud-consent-turn-on').evaluate(e => getComputedStyle(e).outlineWidth), '2px');
    }
  } finally {
    await view.close(); await browser.close(); await new Promise(resolve => server.close(resolve));
  }
});

test('issue 1250 English panel actions and no-text notice remain readable', async () => {
  const root = path.resolve('design/prototypes/picsee-browser/states');
  const server = http.createServer((request, response) => {
    try { response.end(readFileSync(path.join(root, new URL(request.url, 'http://localhost').pathname))); }
    catch { response.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const browser = await chromium.launch();
  const view = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  try {
    for (const theme of ['light', 'dark']) {
      const origin = `http://127.0.0.1:${server.address().port}`;
      await view.goto(`${origin}/capture-thumbnail.html?kind=notext&theme=${theme}&lang=en`);
      assert.equal(await view.locator('#notext-label').textContent(), 'No text found · Clipboard unchanged');
      await view.goto(`${origin}/capture-thumbnail.html?kind=text&reason=quota&panel=1&theme=${theme}&lang=en`);
      const foot = await view.evaluate(() => {
        const parent = document.querySelector('#panel .foot').getBoundingClientRect();
        return [...document.querySelector('#panel .foot').children].map(e => {
          const r = e.getBoundingClientRect(); return { x: r.x, right: r.right, bottom: r.bottom, parentRight: parent.right, parentBottom: parent.bottom };
        });
      });
      assert.ok(foot.every(r => r.right <= r.parentRight && r.bottom <= r.parentBottom), `${theme}: English panel action clipped`);
      assert.equal(await view.locator('#panel-copy').textContent(), 'Copy');
    }
  } finally {
    await view.close(); await browser.close(); await new Promise(resolve => server.close(resolve));
  }
});

test('issue 1250 fix1 global consent retains the app catalogue disclosure and controls', () => {
  const catalogue = JSON.parse(readFileSync(new URL('../../App/Resources/Localizable.xcstrings', import.meta.url), 'utf8')).strings;
  const key = Object.keys(catalogue).find(k => k.startsWith('Only the image you ask to recognise, or the area you select with Recognise Text in the Capture Bar, is sent to Baidu after you agree'));
  assert.ok(key);
  const translated = (key, lang) => catalogue[key].localizations[lang].stringUnit.value;
  const html = readFileSync(new URL('../../design/prototypes/picsee-browser/states/settings.html', import.meta.url), 'utf8');
  const swift = readFileSync(new URL('../../App/UI/CloudRecognitionSettingsGroup.swift', import.meta.url), 'utf8');
  const dialog = swift.split('static func consentAlert(')[1]?.split('private let environment:')[0];
  assert.ok(dialog, 'read the actual consentAlert body');
  assert.ok(dialog.includes(`alert.informativeText = localize(${JSON.stringify(key)})`),
    'page 35 must follow the disclosure key used by consentAlert');
  assert.ok(dialog.includes('TermsLinkButton(title: localize("Baidu Terms of Service"), open: { openURL(termsURL) })'),
    'page 35 must follow the terms control used by consentAlert');
  const termsURL = swift.match(/static let termsURL = URL\(string: "([^"]+)"\)!/)?.[1];
  assert.ok(termsURL, 'consentAlert termsURL');
  assert.ok(html.includes(`id="cloud-consent-terms" href="${termsURL}"`),
    'page 35 terms link differs from consentAlert');
  const first = {
    'zh-Hans': '只有你同意向这个服务主机上传并选择「识别文字」后，才会把你要识别的那张图片，或你在截图工具条用「识别文字」框选的区域，发送给百度。',
    en: 'Only the image you ask to recognise, or the area you select with Recognise Text in the Capture Bar, is sent to Baidu after you agree for this service host and choose Recognise Text.'
  };
  for (const [lang, replacement] of Object.entries(first)) {
    const original = translated(key, lang);
    const suffix = original.slice(original.indexOf(lang === 'en' ? ' Selecting text directly' : '在图片上直接选字'));
    assert.ok(suffix);
    const expected = replacement + suffix;
    assert.ok(html.includes(expected), `${lang} disclosure differs from app suffix`);
    for (const control of ['Use Baidu to recognise text?', 'Agree and Turn On', 'Cancel', 'Baidu Terms of Service']) {
      assert.ok(html.includes(translated(control, lang)), `${lang} ${control} differs from app`);
    }
  }
  assert.match(html, /id="cloud-consent-cancel"/);
  assert.match(html, /id="cloud-consent-turn-on"[^>]*data-default/);
  assert.match(html, /id="cloud-consent-terms"/);
  assert.doesNotMatch(html, /id="cloud-consent-(?:local|agree)"/);
});

test('issue 1250 fix1 Capture ask quoting and app panel wording', () => {
  const html = readFileSync(new URL('../../design/prototypes/picsee-browser/states/capture-thumbnail.html', import.meta.url), 'utf8');
  const catalogue = JSON.parse(readFileSync(new URL('../../App/Resources/Localizable.xcstrings', import.meta.url), 'utf8')).strings;
  assert.match(html, /截图工具条用「识别文字」框选/);
  assert.doesNotMatch(html, /『识别文字』/);
  assert.ok(html.includes(catalogue['Recognise as Table'].localizations.en.stringUnit.value));
  assert.doesNotMatch(html, /Recognise as Table Again/);
  assert.ok(html.includes(catalogue['Recognised Text'].localizations.en.stringUnit.value));
});

test('issue 1250 fix1 consent selectors carry the catalogue controls in each language', () => {
  const html = readFileSync(new URL('../../design/prototypes/picsee-browser/states/settings.html', import.meta.url), 'utf8');
  const catalogue = JSON.parse(readFileSync(new URL('../../App/Resources/Localizable.xcstrings', import.meta.url), 'utf8')).strings;
  const pairs = [
    ['cloud-consent-title', 'Use Baidu to recognise text?'],
    ['cloud-consent-turn-on', 'Agree and Turn On'],
    ['cloud-consent-cancel', 'Cancel'],
    ['cloud-consent-terms', 'Baidu Terms of Service'],
  ];
  for (const [id, key] of pairs) {
    const zh = html.match(new RegExp(`id="${id}"[^>]*>([^<]*)<`))?.[1];
    const en = html.match(new RegExp(`document\\.getElementById\\('${id}'\\)\\.textContent = '([^']*)'`))?.[1];
    assert.equal(zh, catalogue[key].localizations['zh-Hans'].stringUnit.value, `${id} Chinese`);
    assert.equal(en, catalogue[key].localizations.en.stringUnit.value, `${id} English`);
  }
});
