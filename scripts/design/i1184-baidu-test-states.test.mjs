// #1184 (spec #1183, EXT-04, P7-12): state 35 draws every Baidu OCR Test state in Settings › 文字识别.
// The page keeps the case table and the render function between `// ocr-test:start` and `// ocr-test:end`;
// this test evaluates that block and checks the cases, the exact #1183 copy and the saved-keys row order.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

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
