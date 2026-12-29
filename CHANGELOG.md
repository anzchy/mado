# Changelog

## Unreleased

## v0.0.4 (2026-12-28, tag `mado-v0.0.4-rc.2`, build 3196)

The second 0.0.4 candidate is the 0.0.4 release. It also contains everything listed under rc.1.

Baidu for text in Captures, and clearer feedback in Annotate Mode. All of these are `Partial` in the [feature ledger](docs/feature-ledger.md).

### Added

- **Recognise Text from the Capture Bar can use Baidu** when Cloud Recognition is on, your keys are saved and you agreed that Captures can be uploaded. Mado sends the selected area in the background, without opening a window. After 10 seconds, or when Baidu fails, your Mac recognises the text instead. If you agreed earlier for viewer images only, Mado asks once before the first Capture upload; if you decline, Captures stay on your Mac, and Settings › Screenshots lets you change that (EXT-05, EXT-04, PREF-01).
- **Progress and Cancel**: when recognition from the Capture Bar takes longer than about half a second, a notice says so and can cancel it. If you copied something else meanwhile, it is not overwritten: the notice says "Not copied", and the panel lets you copy the text (EXT-05).
- **The reason when Baidu wasn't used**: quota, keys, no network, timeout or another failure, in the notice and the text panel, in the viewer and for Captures (EXT-01, EXT-05).
- **Annotate Mode feedback**: the tool strip shows hover, pressed and focused states; Copy and Save confirm on the image, Save names the file and offers Show in Finder; the button reads 存储… when a save panel will open (EDIT-07, EDIT-08).

### Fixed

- On-device Recognition that fails inside the app is tried once more in a separate process. On macOS 27 this recovers from a cleared recognition cache, and a Baidu failure no longer ends in "Unable to recognise text" for that reason (EXT-04, EXT-05).
- The text tool in Annotate Mode shows its T icon in every language.
- Settings keeps the open-at-login row in place while its switch is being changed.

### Known limits

- Not yet checked on a device: a successful Baidu answer for a Capture, and macOS 27 (#1255).
- A table request from the Capture Bar opens Mado's viewer window when Mado wasn't running (#1273).
- In a very narrow window the English engine label can overlap the text panel's close button (#1268).
- The limits listed under rc.1 still apply.

## v0.0.4-rc.1 (2026-12-22, release candidate)

Rotate, flip, save and export edited images. All of these are `Partial` in the [feature ledger](docs/feature-ledger.md): automated tests cover them, and the signed-build device checks are still open (#1052, #1062, #1068).

### Added

- **Rotate and flip** (View › Rotate Left ⌘R, Rotate Right ⌥⌘R, Flip Horizontal ⇧⌘H, Flip Vertical ⇧⌘V; also in the viewer toolbar's more menu), with undo and redo. Mado never writes to the original file. GIF, PDF and RAW can't be rotated or flipped; the menu items are greyed out with the reason shown under them (EDIT-01).
- **Save Copy** (⌘S): saves the edited image next to the original as `<name>-edited.<ext>`, then `-edited-2` and so on, never overwriting a file. JPEG and PNG keep their format; transparent results and other formats are saved as PNG. GPS data is removed (EDIT-03).
- **Export…** (File menu): choose JPEG or PNG, size, quality and whether to remove metadata, then a destination. The source file can't be the destination, and an existing file stays intact if you cancel or the write fails (EDIT-03).
- **Unsaved edits prompt**: leaving an image with unsaved edits (←/→, back to the grid, another folder, closing the window, ⌘Q, logging out or restarting) asks to Save Copy, Don't Save or Cancel. The title bar shows an edited dot until the copy is saved (EDIT-06).
- **Test button for the Baidu keys** in Settings › Screenshots › Text Recognition. It sends one built-in sample image (never your images), only with Cloud Recognition on and your consent, and explains each failure in one line (EXT-04).

### Fixed

- The album's top strip moves the window again and follows the title-bar double-click setting (FOLDER-01).
- For a symlinked folder, the title-bar proxy icon points to the real folder.
- Reopening Mado from the Capture Bar restores the viewer. Text Only stays tied to its own screenshot. A declined Downloads paging prompt is remembered.

### Known limits

- Crop for ordinary images is not in this version (EDIT-02); cropping is still available in Annotate Mode.
- Save Copy can't yet combine unsaved annotations and an unsaved rotation in one copy; it says so and keeps your edits.
- Not yet checked in a signed build on a real Mac: rotate and flip, Save Copy and Export in the sandbox, and the unsaved-edits prompt. Retina (2x) and VoiceOver paths are not verified.

## v0.0.3 (2026-12-07)

Recognise tables. All of these are `Partial` in the [feature ledger](docs/feature-ledger.md).

### Added

- **Recognise Table** (View › Recognise Table…; the Capture Bar's 识别表格 button and ⌃⌥5; the Capture Thumbnail; 按表格重新识别 in the recognised-text panel): sends the image to the table service you set up (DeepSeek or a custom address) after you agree for that host. The result panel shows the image beside an editable table with undo; Copy Table writes HTML and tab-separated text, so it pastes as a table into Word, Excel or Numbers. Images are sent without EXIF, GPS or other metadata (EXT-06).
- **Settings › Screenshots › Table Recognition**: service, access key (kept in the Keychain per service and address), the host images go to, a Test with a built-in sample table, and an Advanced address and model. First use of Recognise Table without a service opens a setup sheet, then continues with the same image.
- **Capture Bar**: icon-only bar; a right-click and 「…」 menu; the collapsed icon offers Show, Open Mado and Quit Capture Bar.
- Cloud Recognition has its own group in Settings › Screenshots, with one-line hints and help links.

### Changed

- Privacy wording now describes Cloud Recognition for text and tables as uploads to the service the user configures, with consent for each service host. The About panel, Settings, README and release-notes template no longer present Baidu as the only service.

### Known limits

- Table Recognition is tested with automated tests and fake networks only; a real DeepSeek call, the real Keychain and the signed build are not verified on a device.

## v0.0.2 (2026-11-24)

Capture, annotate and recognise text. Mado now covers the path from taking a screenshot to marking it up and copying its text. All of these are `Partial` in the [feature ledger](docs/feature-ledger.md): they work and have a real-device record, with limits stated there.

### Added

- **Capture Bar**: capture a region, a window or the full screen from a floating bar or global shortcuts (⌃⌥1/2/3; ⌃⌥4 captures and recognises text; ⌃⌥0 shows or hides the bar). Shots are saved as `mado-YYYYMMDDHHmmss.png` in the Capture Folder and copied to the clipboard. The first capture asks for Screen Recording permission. Settings → Capture.
- **Capture Thumbnail**: after a capture, copy, annotate, open in Mado or move to Trash.
- **Annotate Mode** (View › Annotate, ⌘E): arrow, rectangle, text, highlighter, pen, numbered marks, mosaic or solid redaction, and crop, with undo and redo. ⌘S saves `<name>-annotated.<ext>` next to the original without overwriting it; ⌘C copies the result.
- **Text recognition**: select text directly on an image and copy it, or use Recognise Text (viewer or Capture Bar) to copy a whole image's text. It runs on your Mac by default (On-device Recognition).
- **Cloud Recognition** (optional, off by default): with your own Baidu AI Cloud keys and your agreement, Recognise Text can use Baidu's General Text Recognition (通用文字识别). The result says which engine was used. Settings names the Baidu product you must enable.

### Changed

- About and the privacy text now say that images stay on your Mac, with Cloud Recognition as the one exception.

### Known limits

- Rotate and flip are not in the viewer yet, so text selection after a rotate or flip is not covered.
- The Capture Thumbnail has no Recognise Text button yet; use the Capture Bar's recognise button or ⌃⌥4.
- Tested on a Mac mini at 1x with synthetic and manual input. Retina (2x), VoiceOver paths and some first-run permission flows are not verified.

## v0.0.1 (unreleased)

### Known issues

These are test-suite issues, not app behaviour.

- The same class of race (an assertion reads one layer before another async layer has settled) has recurred in the t231 tests (#333, #352). A shared wait helper and a forced-delay test seam are proposed as follow-up work.
