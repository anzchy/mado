// node --test scripts/design/*.test.mjs (run by npm run design:check). Each case changes one source the check reads
// and expects the named disagreement; the first case is the repository as it is.
import test from 'node:test';
import assert from 'node:assert/strict';
import { FILES, KEY_HANDLERS, KEY_SITES, check, readRepo } from './shortcut-model.mjs';

const withChange = (file, edit) => f => (f === file ? edit(readRepo(f)) : readRepo(f));
const replaceOnce = (from, to) => source => {
  assert.ok(source.includes(from), `fixture anchor missing: ${from}`);
  return source.replace(from, to);
};
const fails = (read, pattern) => {
  const problems = check(read);
  assert.ok(problems.some(p => pattern.test(p)), `expected ${pattern}, got:\n${problems.join('\n') || '(no problems)'}`);
};

test('the shortcut page equals the implemented commands', () => {
  assert.deepEqual(check(), []);
});

test('i1050 crop draft keys are listed on the shortcuts page', () => {
  const sites = KEY_SITES['Packages/MadoKit/Sources/MadoMacUI/Canvas/CanvasView.swift'];
  assert.equal(sites[53], 'key:crop-cancel');
  assert.equal(sites[36], 'key:crop-accept');
  for (const code of [123, 124, 125, 126]) assert.equal(sites[code], 'key:crop-arrows');
  for (const id of ['crop-cancel', 'crop-accept', 'crop-arrows'])
    assert.match(readRepo(FILES.page), new RegExp(`data-shortcut="key:${id}"`));
  assert.deepEqual(check(), []);
});

test('i144 Control-Return is a listed grid menu entry', () => {
  assert.match(readRepo(FILES.page), /data-shortcut="key:grid-context-menu"[^\n]*<kbd>⌃<\/kbd><kbd>Return<\/kbd>/);
  assert.deepEqual(check(), []);
});

test('i144 checker rejects a changed grid menu modifier', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Grid/GridBrowserView.swift',
    replaceOnce('contextModifiers == .control', 'contextModifiers == .command')),
  /key:grid-context-menu: .*GridBrowserView\.swift no longer matches/);
});

test('a newly implemented CommandID that the page lacks fails', () => {
  const read = withChange(FILES.commandID, s => s
    .replace('case preview, previous,', 'case rotate, preview, previous,')
    .replace('case .preview: " "', 'case .rotate: "r"\n        case .preview: " "')
    .replace('public var isImplemented: Bool { [.preview,', 'public var isImplemented: Bool { [.rotate, .preview,'));
  fails(read, /code implements command:rotate \(R,/);
});

test('a command removed from the implemented set but still on the page fails', () => {
  fails(withChange(FILES.commandID, replaceOnce('.zoomIn, .zoomOut, .search', '.zoomIn, .search')),
    /page lists command:zoomOut .*which the code does not implement/);
});

test('a new keyed menu item fails until the page lists it', () => {
  fails(withChange(FILES.menu, replaceOnce('app.addItem(withTitle: String(localized: "Show All")',
    'app.addItem(withTitle: String(localized: "Print"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "p")\n        app.addItem(withTitle: String(localized: "Show All")')),
  /code implements menu:Print \(⌘P,/);
});

test('a changed modifier mask fails on the row that shows the old keys', () => {
  fails(withChange(FILES.menu, replaceOnce('sidebar.keyEquivalentModifierMask = [.control, .command]',
    'sidebar.keyEquivalentModifierMask = [.option, .command]')),
  /menu:Hide sidebar .* shows ⌃ ⌘ S, the code has ⌥ ⌘ S/);
});

test('a page row with the wrong keys fails', () => {
  fails(withChange(FILES.page, replaceOnce('data-shortcut="menu:Quit Mado"><span class="name">退出 Mado</span><span class="keys"><kbd>⌘</kbd><kbd>Q</kbd>',
    'data-shortcut="menu:Quit Mado"><span class="name">退出 Mado</span><span class="keys"><kbd>⌘</kbd><kbd>W</kbd>')),
  /menu:Quit Mado .* shows ⌘ W, the code has ⌘ Q/);
});

test('a page row for an Edit-menu key is refused', () => {
  fails(withChange(FILES.page, replaceOnce('data-shortcut="menu:Quit Mado"', 'data-shortcut="menu:Quit Mado|menu:Undo"')),
    /page lists menu:Undo, which is excluded/);
});

test('a key handler that no longer matches its anchor fails', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Canvas/CanvasView.swift',
    replaceOnce('if event.keyCode == 48 { onTab?(', 'if event.keyCode == 49 { onTab?(')),
  /key:viewer-tab: .*CanvasView\.swift no longer matches/);
});

test('i1050 the viewer Tab anchor matches the ordinary handler only', () => {
  const handler = KEY_HANDLERS.find(h => h.id === 'key:viewer-tab');
  const source = readRepo(handler.file);
  assert.equal(source.match(new RegExp(handler.anchor.source, 'g'))?.length, 1, 'one viewer Tab site');
});

test('a key equivalent in a shape the parser does not read fails', () => {
  fails(withChange(FILES.menu, replaceOnce('let recentItem = NSMenuItem(title: String(localized: "Open Recent"), action: nil, keyEquivalent: "")',
    'let recentItem = NSMenuItem(title: String(localized: "Open Recent"), action: nil, keyEquivalent: "r")')),
  /found \d+ literal key equivalents .* but parsed \d+/);
});

// #214 fix round 1. Every row on the page is compared (gpt F1), every keyDown site is accounted for (opus M1), and a
// modifier mask belongs to its own item's statements (opus L3).
const CARD_END = '<li class="row" data-shortcut="menu:Hide sidebar">';
test('a visible row without data-shortcut fails', () => {
  fails(withChange(FILES.page, replaceOnce(CARD_END,
    '<li class="row"><span class="name">旋转</span><span class="keys"><kbd>⌘</kbd><kbd>R</kbd></span></li>\n        ' + CARD_END)),
  /row 旋转 .*has no data-shortcut/);
});

test('a keycap outside a row fails', () => {
  fails(withChange(FILES.page, replaceOnce('</ul>\n    </section>\n    <section class="shortcut-card" id="card-viewer"',
    '</ul><p class="hint">按 <kbd>⌘</kbd><kbd>R</kbd> 旋转</p>\n    </section>\n    <section class="shortcut-card" id="card-viewer"')),
  /2 keycaps sit outside a row/);
});

test('a row without a name fails', () => {
  fails(withChange(FILES.page, replaceOnce('<span class="name">退出 Mado</span>', '<span class="name"></span>')),
    /menu:Quit Mado has no name/);
});

test('a new keyDown case fails until it is declared', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Grid/GridShellView.swift',
    replaceOnce('case 124: onAdjust?(8)', 'case 124: onAdjust?(8)\n        case 51: onAdjust?(0)')),
  /GridShellView\.swift handles key code 51, which KEY_SITES does not declare/);
});

test('a new keyCode comparison in another file fails until it is declared', () => {
  fails(withChange('App/UI/SettingsPanelWindow.swift',
    replaceOnce('override func cancelOperation(_ sender: Any?) { performClose(sender) }',
      'override func cancelOperation(_ sender: Any?) { performClose(sender) }\n    override func keyDown(with event: NSEvent) { if event.keyCode == 51 { return } }')),
  /SettingsPanelWindow\.swift handles key code 51, which KEY_SITES does not declare/);
});

test('capture overlay Esc exclusion does not hide another Esc handler in the same file', () => {
  fails(withChange('App/CaptureHelper/CaptureSelectionPanel.swift',
    replaceOnce('override var canBecomeKey: Bool { true }',
      'override var canBecomeKey: Bool { true }\n    func secondHandler(_ event: NSEvent) { if event.keyCode == 53 { return } }')),
  /CaptureSelectionPanel\.swift handles an undeclared second key code 53 site/);
});

test('capture overlay Esc exclusion does not hide a second switch case', () => {
  fails(withChange('App/CaptureHelper/CaptureSelectionPanel.swift',
    replaceOnce('override var canBecomeKey: Bool { true }',
      'override var canBecomeKey: Bool { true }\n    func secondHandler(_ event: NSEvent) { switch event.keyCode { case 53: return; default: return } }')),
  /CaptureSelectionPanel\.swift handles an undeclared second key code 53 site/);
});

test('a new code in a key code list fails until it is declared', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Canvas/CanvasView.swift',
    replaceOnce('![36, 49, 76].contains(event.keyCode)', '![36, 49, 51, 76].contains(event.keyCode)')),
  /CanvasView\.swift handles key code 51, which KEY_SITES does not declare/);
});

test('a key code list without a leading ! is read too', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Canvas/CanvasView.swift',
    replaceOnce('![36, 49, 76].contains(event.keyCode)', '[36, 49, 51, 76].contains(event.keyCode)')),
  /CanvasView\.swift handles key code 51, which KEY_SITES does not declare/);
});

test('a new SwiftUI key press fails until it is declared', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/DesignSystem/Components/DesignComponents.swift',
    replaceOnce('.onKeyPress(.space, action: activateFromKeyboard)', '.onKeyPress(.space, action: activateFromKeyboard).onKeyPress(.return, action: activateFromKeyboard)')),
  /DesignComponents\.swift handles key code return, which KEY_SITES does not declare/);
});

test('a declared key site that is gone fails', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Grid/GridShellView.swift', replaceOnce('case 124: onAdjust?(8)\n', '')),
    /KEY_SITES declares key code 124 in .*GridShellView\.swift, which no longer handles it/);
});

test('a modifier mask set in a later function does not change an earlier item', () => {
  const read = withChange(FILES.menu, s => replaceOnce('settings.keyEquivalentModifierMask = [.command]\n', '')(s)
    .replace('@objc private func showDiagnostics(', 'func laterSettings() { let settings = NSMenuItem(); settings.keyEquivalentModifierMask = [.option] }\n    @objc private func showDiagnostics('));
  assert.deepEqual(check(read), []);
});

// #348 fix round 2. Zoom commands show their ⌘ form, then the bare key; ⌘= is the one undisplayed alias.
const ZOOM_ROW = '<kbd>⌘</kbd><kbd>+</kbd><kbd>⌘</kbd><kbd>−</kbd><kbd>+</kbd><kbd>−</kbd>';
test('the ⌘= exclusion does not hide the bare zoom key', () => {
  fails(withChange(FILES.page, replaceOnce(ZOOM_ROW, '<kbd>⌘</kbd><kbd>+</kbd><kbd>⌘</kbd><kbd>−</kbd><kbd>−</kbd>')),
    /command:zoomIn\|command:zoomOut .* shows ⌘ \+ ⌘ − −, the code has ⌘ \+ ⌘ − \+ −/);
});

test('the ⌘= exclusion does not hide the shown ⌘ form', () => {
  fails(withChange(FILES.page, replaceOnce(ZOOM_ROW, '<kbd>⌘</kbd><kbd>−</kbd><kbd>+</kbd><kbd>−</kbd>')),
    /command:zoomIn\|command:zoomOut .* shows ⌘ − \+ −, the code has ⌘ \+ ⌘ − \+ −/);
});

test('the ⌘= exclusion does not hide another extra alternate', () => {
  fails(withChange(FILES.commandID, replaceOnce('CommandKeyBinding(key: "=", command: true)',
    'CommandKeyBinding(key: "=", command: true), CommandKeyBinding(key: "*", command: true)')),
  /command:zoomIn\|command:zoomOut .* the code has ⌘ \+ ⌘ − \+ ⌘ \* −/);
});

test('a ⌘= on the page is refused while it is an undisplayed alias', () => {
  fails(withChange(FILES.page, replaceOnce(ZOOM_ROW, '<kbd>⌘</kbd><kbd>+</kbd><kbd>⌘</kbd><kbd>−</kbd><kbd>+</kbd><kbd>⌘</kbd><kbd>=</kbd><kbd>−</kbd>')),
    /command:zoomIn\|command:zoomOut .* the code has ⌘ \+ ⌘ − \+ −/);
});

test('an excluded alias the code no longer installs fails', () => {
  fails(withChange(FILES.commandID, replaceOnce('CommandKeyBinding(key: "=", command: true)', 'CommandKeyBinding(key: "*", command: true)')),
    /UNDISPLAYED_ALIASES names ⌘= for zoomIn, which the code no longer installs/);
});

test('a bare fit key on the page without the ⌘ form fails', () => {
  fails(withChange(FILES.page, replaceOnce('<kbd>⌘</kbd><kbd>9</kbd><kbd>0</kbd>', '<kbd>0</kbd>')),
    /command:fit \(适应窗口\) shows 0, the code has ⌘ 9 0/);
});

test('i690 the page lists ⌘E and ⌘S for Annotate Mode', () => {
  assert.match(readRepo(FILES.page), /data-shortcut="menu:Annotate"[^\n]*<kbd>⌘<\/kbd><kbd>E<\/kbd>/);
  assert.match(readRepo(FILES.page), /data-shortcut="menu:Save Annotated Copy"[^\n]*<kbd>⌘<\/kbd><kbd>S<\/kbd>/);
});

test('i690 the Annotate Mode character exclusion covers only its own file', () => {
  fails(withChange('Packages/MadoKit/Sources/MadoMacUI/Chrome/ViewerChromeOverlay.swift',
    source => `${source}\n// let typed = event.charactersIgnoringModifiers\n`),
  /ViewerChromeOverlay\.swift reads typed characters/);
});

test('i687b only the focused recognition notice may read its Space or Return key', () => {
  const notice = 'App/TextRecognition/RecogniseTextViews.swift';
  assert.equal(check().filter(p => p.includes(notice)).length, 0);
  fails(withChange(notice, source => `${source}\n// let extra = event.charactersIgnoringModifiers\n`),
    /RecogniseTextViews\.swift reads typed characters outside its declared site/);
});

test('i687c only the helper text panel\'s Edit key equivalents may read typed characters there', () => {
  const panel = 'App/CaptureHelper/CaptureRecogniseText.swift';
  assert.equal(check().filter(p => p.includes(panel)).length, 0);
  fails(withChange(panel, source => `${source}\n// let extra = event.charactersIgnoringModifiers\n`),
    /CaptureRecogniseText\.swift reads typed characters outside its declared site/);
});

const ANNOTATE_POLICY = 'Packages/MadoKit/Sources/MadoApplication/Annotation/AnnotateMode.swift';

test('i690 the page lists V and R, the Annotate Mode tools', () => {
  const page = readRepo(FILES.page);
  assert.match(page, /data-shortcut="key:annotate-select"[^\n]*<kbd>V<\/kbd>/);
  assert.match(page, /data-shortcut="key:annotate-rectangle"[^\n]*<kbd>R<\/kbd>/);
  assert.deepEqual(KEY_HANDLERS.filter(h => ['key:annotate-select', 'key:annotate-rectangle'].includes(h.id))
    .map(h => [h.id, h.keys, h.file]),
    [['key:annotate-select', ['V'], ANNOTATE_POLICY], ['key:annotate-rectangle', ['R'], ANNOTATE_POLICY]]);
});

test('i690 a page without the R row fails', () => {
  fails(withChange(FILES.page, s => s.replace(/\n[^\n]*data-shortcut="key:annotate-rectangle"[^\n]*/, '')),
    /key:annotate-rectangle/);
});

test('i690 a changed R key in the Annotate policy fails its anchor', () => {
  fails(withChange(ANNOTATE_POLICY, replaceOnce('if letter == "r", plain', 'if letter == "t", plain')),
    /key:annotate-rectangle: .*AnnotateMode\.swift no longer matches/);
});

// #1065: the page-39 sheet is gone (the native departure alert owns Return and Esc), so the Annotate UI file declares
// no key site and a key handler added there fails.
test('i1065 the Annotate UI file handles no keys after the sheet was removed', () => {
  fails(withChange('App/CanvasWindowController+AnnotateUI.swift',
    s => `${s}\nfunc extra(_ event: NSEvent) -> Bool { event.keyCode == 36 }\n`),
    /CanvasWindowController\+AnnotateUI\.swift handles key code 36/);
  assert.equal(check().filter(p => /AnnotateUI/.test(p)).length, 0);
});

const ANNOTATE_KEYS = 'App/CanvasWindowController+Annotate.swift';

test('i690 r1 a new typed-character handler in the Annotate file fails', () => {
  fails(withChange(ANNOTATE_KEYS, s => `${s}\nfunc extra(_ event: NSEvent) -> Bool { event.charactersIgnoringModifiers == "x" }\n`),
    /CanvasWindowController\+Annotate\.swift reads typed characters outside its declared site/);
});

test('i690 r1 a new special-key read in the Annotate file fails', () => {
  fails(withChange(ANNOTATE_KEYS, s => `${s}\nfunc extra(_ event: NSEvent) -> Bool { event.specialKey == .home }\n`),
    /CanvasWindowController\+Annotate\.swift reads typed characters outside its declared site/);
});

test('i690 r1 the Annotate character read must stay at its anchor', () => {
  fails(withChange(ANNOTATE_KEYS, replaceOnce('default: .character(event.charactersIgnoringModifiers ?? "")',
    'default: .character(typed(event))')),
  /CanvasWindowController\+Annotate\.swift no longer reads typed characters at/);
});

// #692: 箭头 A, 文字 T, 荧光笔 H, 画笔 P, 序号 N join V and R; ⌫/⌦ delete the selected mark. All act only in Annotate Mode.
const I692_TOOLS = [['key:annotate-arrow', 'A', '标注中：箭头'], ['key:annotate-text', 'T', '标注中：文字'],
  ['key:annotate-highlighter', 'H', '标注中：荧光笔'], ['key:annotate-pen', 'P', '标注中：画笔'],
  ['key:annotate-step', 'N', '标注中：序号']];

test('i692 the page lists A T H P N, the new Annotate Mode tools', () => {
  const page = readRepo(FILES.page);
  for (const [id, key, name] of I692_TOOLS) {
    assert.match(page, new RegExp(`data-shortcut="${id}"><span class="name">${name}</span><span class="keys"><kbd>${key}</kbd></span>`), id);
  }
  assert.deepEqual(KEY_HANDLERS.filter(h => I692_TOOLS.some(([id]) => id === h.id)).map(h => [h.id, h.keys, h.file]),
    I692_TOOLS.map(([id, key]) => [id, [key], ANNOTATE_POLICY]));
  assert.deepEqual(check(), []);
});

test('i692 the page rows follow the strip order: V A R T H P N', () => {
  const page = readRepo(FILES.page);
  const order = [...page.matchAll(/data-shortcut="(key:annotate-[a-z]+)"/g)].map(m => m[1]);
  assert.deepEqual(order, ['key:annotate-select', 'key:annotate-arrow', 'key:annotate-rectangle', 'key:annotate-text',
    'key:annotate-highlighter', 'key:annotate-pen', 'key:annotate-step']);
});

test('i692 a page without the N row fails', () => {
  fails(withChange(FILES.page, s => s.replace(/\n[^\n]*data-shortcut="key:annotate-step"[^\n]*/, '')), /key:annotate-step/);
});

test('i692 a changed A key in the Annotate policy fails its anchor', () => {
  fails(withChange(ANNOTATE_POLICY, replaceOnce('if letter == "a", plain', 'if letter == "q", plain')),
    /key:annotate-arrow: .*AnnotateMode\.swift no longer matches/);
});

test('i692 delete and forward delete are declared Annotate-only key sites', () => {
  assert.equal(KEY_SITES[ANNOTATE_KEYS][51]?.excluded, 'only in Annotate Mode');
  assert.equal(KEY_SITES[ANNOTATE_KEYS][117]?.excluded, 'only in Annotate Mode');
  fails(withChange(ANNOTATE_KEYS, replaceOnce('case 117: .forwardDelete', 'case 117, 116: .forwardDelete')),
    /CanvasWindowController\+Annotate\.swift handles key code 116/);
});

test('i693 Return and keypad Enter are declared Annotate-only key sites (they apply a pending crop)', () => {
  assert.equal(KEY_SITES[ANNOTATE_KEYS][36]?.excluded, 'only in Annotate Mode');
  assert.equal(KEY_SITES[ANNOTATE_KEYS][76]?.excluded, 'only in Annotate Mode');
  fails(withChange(ANNOTATE_KEYS, replaceOnce('case 36, 76: .returnKey', 'case 36, 76, 52: .returnKey')),
    /CanvasWindowController\+Annotate\.swift handles key code 52/);
});

const RECORDER = 'App/UI/CaptureShortcutField.swift';

test('i685 a stored key code outside the Capture binding files still fails', () => {
  fails(withChange('App/UI/SettingsPanelWindow.swift', s => `${s}\nlet storedKeyCode = event.keyCode\n`),
    /SettingsPanelWindow\.swift reads a key code in a shape this check does not read/);
});

test('i685 the Capture binding files keep key codes as data without page rows', () => {
  assert.deepEqual(check().filter(p => /Capture(Shortcut|HotKey|ShortcutPreferences)|CarbonHotKey/.test(p)), []);
});

test('i685 a new key comparison in the shortcut recorder fails until it is declared', () => {
  fails(withChange(RECORDER, replaceOnce('if plain, event.keyCode == 53 { end(.cancelled); return }',
    'if plain, event.keyCode == 53 { end(.cancelled); return }\n        if event.keyCode == 49 { return }')),
  /CaptureShortcutField\.swift handles key code 49, which KEY_SITES does not declare/);
});

test('i685 the recorder Esc and Delete exclusions fail once the recorder stops handling them', () => {
  fails(withChange(RECORDER, replaceOnce('if plain, [51, 117].contains(event.keyCode) { end(.cleared); return }', '')),
    /KEY_SITES declares key code 51 in App\/UI\/CaptureShortcutField\.swift, which no longer handles it/);
});

test('i685 a second typed-character read in the shortcut recorder fails', () => {
  fails(withChange(RECORDER, s => `${s}\nfunc extra(_ event: NSEvent) -> Bool { event.charactersIgnoringModifiers == "x" }\n`),
    /CaptureShortcutField\.swift reads typed characters outside its declared site/);
});

test('i685 a SwiftUI key press in a binding file still fails', () => {
  fails(withChange('App/CaptureHelper/CarbonHotKeyRegistrar.swift', s => `${s}\n// .onKeyPress(keys: [.escape])\n`),
    /CarbonHotKeyRegistrar\.swift reads a key code in a shape this check does not read: \.onKeyPress/);
});
