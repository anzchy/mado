# Cut-out (delete the page gap in a multi-page table screenshot): grilling record, 2026-12-02

Status: grilled 2026-12-02/03; spec is #986; tickets #989–#998 (T1–T10) are published with blocking edges. This file is the decision record; the spec and tickets are the source for briefs.

## Owner's request (2026-12-02)

「对截图进行 Edit 的时候，碰到这种跨页的表格，我希望把中间页眉页脚部分单独删去，使得表格跨页可以连在一起」. The sample (a prospectus table): the first page's table ends, then a page footer (「1-1-12」), blank space, a page-gap bar, the next page's header (company name, 「招股说明书」), then the table continues.

## Decisions (owner's words in quotes)

| # | Question | Decision |
|---|---|---|
| 1 | How to pick the part to remove | 「鼠标拖拽出一个横向区域」: drag a full-width horizontal band by hand |
| 2 | Auto-detecting headers and footers | 「我手动框，能否自动识别需要你做个 spike」: manual in v1; auto-detection is a separate spike ticket, not in the spec's acceptance |
| 3 | Seam alignment | 「自动对齐」: shift the lower part sideways to line the table borders up with the upper part; when no border can be found, join in place and say so (never guess) |
| 4 | Where it lives | 「做成裁剪的一种」, confirmed as the viewer's Crop (EDIT-02, P5-03), not Annotate Mode (owner chose 「查看器的裁剪」) |
| 5 | Several bands | 「可以」: one image can have several Cut-outs |
| 6 | Recognise Table after the cut | 「Edit 之后还是在 Edit 窗口中……」: the user stays in the viewer and recognises the table on the joined image |
| 7 | Scope and version | 「排在 P5 裁剪之后」: depends on P5-03 (non-destructive EditRecipe) and P5-04 (export); not in v0.0.3 |
| 9 | Alignment when the lower part shifts (2026-12-03) | 「扩大画布」: widen the canvas, never clip content |
| 10 | Alignment scope (2026-12-03) | 「先做 spike 再决定」: alignment algorithm is decided after a spike; first version joins in place |
| 11 | Preview flow (2026-12-03) | 「两步」: adjust the band on the unchanged image, then a preview step with Accept or Cancel |
| 12 | Second test seam (2026-12-03) | 「添加」: add the Recognise Table transport boundary as a second seam (privacy: removed rows never sent) |
| 13 | Rotation while Cut-outs exist (2026-12-03) | 「可以」: refuse 90°/270° rotation until the Cut-outs are removed |
| 8 | Name | 「Cut-out（删中段拼接）」, in GLOSSARY.md under Editing |

## Facts found in the code (main f9b97dc6), for the spec

- Annotate Mode only ever produces an Annotated Copy and the marks cannot be edited again (GLOSSARY, ADR-0020), so a Cut-out does not fit there.
- Crop (EDIT-02), Export (EDIT-03) and unsaved-edit prompts (EDIT-06) are all `Absent`.
- Recognise Table exists in the viewer only as a menu item (View › 识别表格…, no shortcut; shortcut planned under T9 / #880, design merged with ⌃⌥5 for the Capture Bar). It is disabled in Annotate Mode (`canStart` requires `!isAnnotating`) and reads the displayed image, so it must be re-checked against a cropped (recipe) image.
- So the owner's point 6 (「有快捷键就不用做新功能」) does not hold today: the spec must say whether Recognise Table on a Crop result needs its own shortcut (T9) or only needs to work after a Cut-out.

## Open for the spec (not decided yet)

- Alignment algorithm and its fallback wording (a new user-visible string: owner approval needed).
- What a Cut-out looks like while dragging (band overlay, handles) and how it is undone.
- The saved result: new file name, relation to EDIT-03 Export, and whether Recognise Table reads the recipe output or a saved copy.
- Test seam: one highest seam, probably the EditRecipe applied to a fixture image of two table fragments with a known sideways offset.
- Spike ticket for automatic header/footer detection (research only, no acceptance for users).

## Audit 2026-12-03

Blind dual audit of #986 (gpt-6.2-sol high effort read the repo; Agy read the spec text only): both NEEDS-CHANGES. Spec revised (see the issue comment). Notable finding: Recognise Table uploads the original file bytes, so the spec now requires uploading the joined render only. Raw outputs: `~/.mado/herdr/auditor/spec986/`.
