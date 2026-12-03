# v0.0.3 @2x device run on the MacBook (run v003-2x-1202)

Ledger rows: CAP-01, CAP-02 (Capture Bar, thumbnail), CAP-03 Settings 截图 pane, viewer pixels. Issues: #987 (thumbnail labels), #985 (no tooltip), #984 (no Quit; collapsed icon hidden by overflow).

Build: the notarised rc.1 as installed, `/Applications/Mado.app`, Mado 0.0.3, CFBundleVersion 2428 (no rebuild). Machine: MacBook Pro, macOS 27.0.1, built-in Liquid Retina XDR, `NSScreen.backingScaleFactor` 2.0, frame 1512×982 pt, 3024×1964 px. Run on 2026-12-03 about 08:15–08:40 (+08), by an independent tester (not an implementer). Driven in tmux session `picsee-mbp` from Terminal.app. Input all synthetic (System Events AX press, CGEvent mouse and key chords); real mouse not used. The Mac mini GUI lock does not cover the MacBook (status FREE, not acquired). Mado PID 16699; the helper PID 18100 was started by this run through the Settings switch, quit after a path check. No Allow, TCC or Sparkle prompt appeared (Sparkle auto-check is on on this machine). Evidence stays on the MacBook (`~/.picsee/device-runs/v003-2x-1202/shots/`, they show the owner's desktop); the verdict is `~/.mado/device/v003-2x-1202/verdict.md` on the mini.

## Results

| # | Check | Result | Notes |
|---|---|---|---|
| 1a | Capture Bar frame and look | pass | Window 297×40 pt (594×80 px); icons crisp, no seams |
| 1b | Hover tooltips | NOT VERIFIED (visual) | No tooltip window appeared under synthetic hover (6 s). The owner then saw none with a real pointer: #985. AX help of the 7 buttons reads name plus shortcut |
| 1c | Collapse and restore | pass with deviation | Chevron collapses it; restore with ⌃⌥0 (CGEvent chord; System Events keystroke did not trigger the hotkey in 5 tries) and an AX press of the status item. The icon is hidden by the menu-bar overflow, so it could not be clicked: noted in #984 |
| 2 | Full-screen capture pixels | pass | ⌃⌥3: clipboard PNG and saved file both 3024×1964; no cursor in a 200×200 crop at the pointer. "Save captures" is off for the owner, so the file came from the thumbnail's Save and was deleted afterwards after a name check |
| 3 | Thumbnail at @2x | FAIL (minor) | Window 272×217 pt; labels "Open in Mado" and "Recognise Table" truncated to "Open in Ma…" and "Recognise…"; first-row buttons at y 819, 819, 815 pt. 识别文字 and Trash not shown (saving is off). English only: #987 |
| 4 | Cloud-off dialog → Cancel | NOT VERIFIED | Needs cloud recognition off; the AX press was blocked by the permission classifier before it ran and was not worked around. Cloud stayed on; Recognise Table was never clicked; no recognition request |
| 5 | Settings 截图 pane | partial | Light and English pass: four scrolled shots (760×514 pt), no clipped text, overlaps or seams; Test not pressed. Dark and Chinese NOT VERIFIED (need a setting change) |
| 6 | Viewer pixels | 100% pass; 200% NOT VERIFIED | 1024×768 checkerboard at "1:1 · 100%": in a 200×100 px region every neighbouring pixel pair contrasts (19900/19900 horizontal, 19800/19800 vertical) and only black and white occur, so 1 image px = 1 device px. The zoom steps are 125, 156.25, 195.31, 244.14 %: no 200% stop. Text-selection alignment NOT VERIFIED (fixture has no text) |
| 7 | State as found | pass | Capture Bar switch on → on; cloud recognition on → on (never changed); clipboard (plain text, 11 bytes) restored and compared; Downloads back to its 21 `mado-*` files; no Mado process left |

## Deviations and limits

- All input synthetic; real mouse not tried. Visual tooltips were not seen (#985).
- `scp` was used once by mistake to copy a helper script; everything else went through `rsync`.
- English UI, light appearance only. Dark, Chinese, a 200% zoom stop, the cloud-off dialog and Cancel path at @2x are not verified.
- Settings panes other than 截图, the grid and Annotate Mode were not part of this run.
- The multi-display Capture Bar bug (hotkey with the bar on another display) needs a second display and was not run.

## Proposed ledger limits (for the ledger owner; no status change)

- CAP-01, CAP-02: @2x (MacBook, rc.1, synthetic input): bar frame and icons, full-screen capture size 3024×1964, Settings 截图 pane in light and English pass; thumbnail labels clipped (#987); tooltips not shown (#985); collapsed icon not clickable behind menu-bar overflow (#984). Dark, Chinese and the cloud-off dialog at @2x are NOT VERIFIED.
