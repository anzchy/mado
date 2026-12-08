# EditRecipe (P5-03, #1001): grilling record, 2026-12-07

Status: grilled 2026-12-07; next steps are `/to-spec` and `/to-tickets` (owner triggers). #1001 is in milestone v0.0.4. It blocks the Cut-out chain (#992, #994); #997 also needs P5-04 (#1002).

## Owner's request (2026-12-07)

「把 #1001 也放进 v0.0.4, 然后 /grill-with-docs」

## Decisions (owner chose the recommended answer each time, via AskUserQuestion)

| # | Question | Decision |
|---|---|---|
| 1 | Scope of P5-03 | 「旋转+翻转+裁剪+撤销重做」: rotation in 90° steps, horizontal/vertical flip, free and fixed-ratio Crop, undo/redo. Saving (P5-04) and the unsaved-edit prompt (P5-07) are not in this ticket. No free-angle (straighten) rotation. |
| 2 | Relation to Annotate Mode's own crop (EDIT-07) | 「两者分开，各管各的」: EditRecipe is the viewer's non-destructive transform; Annotate Mode keeps its own annotation and crop and is not touched. Cut-out hangs on EditRecipe only. |
| 3 | Order and coordinates | 「先方向后裁剪，整数像素框」: Orientation first, then the rectangular Crop; the Crop box is stored in whole pixels of the image after Orientation. Preview and export share one transform function. Changing the Orientation turns an existing Crop box with the image content instead of resetting it. Matches the Cut-out order (Orientation, Cut-outs, rectangular Crop); decision 13 of the Cut-out record (refuse 90°/270° while Cut-outs exist) still applies. |
| 4 | Fixed ratios | 「1:1、4:3、16:9、3:2 + 原图比例」, each switchable between landscape and portrait; no custom ratio input. Exact zh/en labels are user-visible strings: the spec proposes them and the owner confirms before implementation. |
| 5 | Entry and undo | 「Viewer 工具栏/菜单，每步一次撤销」: viewer toolbar/menu entry, no separate edit mode; rotate, flip and each confirmed Crop are one UndoManager step each; the system Edit menu Undo/Redo and ⌘Z/⇧⌘Z work. The recipe is not kept across closing the window or relaunching (ADR-0007). |

## Cross-checks

- ADR-0007 (edit saved as new file, recipe not persisted) holds; no new ADR needed.
- Ledger EDIT-01/EDIT-02 acceptance is unchanged; EDIT-07 is untouched.
- Open for the spec: test seam (proposed: an EditRecipe applied to a fixture image, compared with the preview output), the user-visible strings, the exact keyboard shortcuts.
