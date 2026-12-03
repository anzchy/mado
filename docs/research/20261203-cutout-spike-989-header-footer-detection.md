# Spike #989: can Mado find the footer, page-gap bar and next header automatically?

Throwaway prototype only. No product code, no commit, nothing uploaded. All numbers below come from runs I did; raw output is next to this file (`results-fix.tsv`, `results-fix-v1.tsv`, `time-fix*.txt`). Code: `src/gen.swift` (fixture generator), `src/det/det.swift` + `src/det/main.swift` (two detectors and the scorer). Fixtures: `fix/` (86 PNG + `manifest.json` with the ground truth).

## Verdict

**Recommend only as a suggestion the user can drag away.** Do not recommend as automatic selection and do not let it replace the manual drag (matches the spec).

- On the one real prospectus capture both approaches propose the exact band. That is one sample, not evidence of generality.
- On 66 synthetic two/three-page fixtures neither approach is reliably exact. Where it is wrong it usually over-cuts a few px of the table border (so a silent auto-apply would damage the table). A visible pre-filled band that the user checks and nudges is fine; a silent cut is not.
- False positives on tables without a page break: Approach B (Vision + profile): 0 of 20. Approach A (profile only): 4 false suggestions in 3 of 20 images.

## Method

Both approaches return a half-open band `[top, bottom)` in image rows.

- **A, pure image profile.** Dominant luminance = background. Ink = |lum - bg| > 24. Rows that are flat across >=97% of the width and differ from the background, in runs >= 6 px, are "bar rows" (the grey page-gap bar) and are removed from the ink map. Then:
  1. Find vertical table borders (columns with a vertical ink run >= max(48, H/20) px). With >= 2 such lines, a row belongs to the table if >= half of them are ink on that row; table parts are runs >= 36 px; each gap >= 8 px between two parts is a band `[end of part i + 1, start of part i+1)` (path "verticals").
  2. Fallback when there are no vertical borders (hlines-only or borderless tables): anchor on a bar >= 4 px; top = after the last row above it whose ink is >= 40% of the width; bottom = end of the first ink block below the bar (blank run >= max(12, H/50) ends it), then snapped to the next ink row (path "bar-fallback").
- **B, Apple Vision text + profile.** `VNRecognizeTextRequest` (accurate, languages zh-Hans and en-US, no language correction). Footer = a box whose text matches a page-number pattern (`1-1-12`, `- 3 -`, `Page n of m`, `第 n 页`, `n / m`, bare number), is horizontally centred (+-20%) and is isolated (no other ink on its rows outside the box +-8 px; that rejects a number sitting in a table cell). Top = footer top, snapped upward through blank rows to the last ink row (the table's bottom edge). Header = the first OCR text line below the footer (skipping the bar), plus a thin wide line within 3 text heights below it (the header rule). Bottom = snapped down through blank rows to the next ink row. If there is no ink below, no band.

Scoring against ground truth per page break: table part A ends at row `A` (last ink row of the table: border, or last text row for borderless), table part B starts at `B`, page furniture (footer top to header rule bottom) is `[cTop, cBot)`.
- UNDER = band leaves footer/gap/header ink (top > cTop or bottom < cBot).
- OVER-INK = band removes table ink (top < A - 2 or bottom > B + 2).
- EXACT = both edges within the table-edge zone (top in [A-2, A_padding+2], bottom in [B_padding-2, B+2]) and no UNDER/OVER.
- COVER+slack = covers all furniture without eating table ink but leaves blank slack.
- MISS = no suggestion near the break. False suggestion = a band that matches no truth band.

## Fixtures

| Set | Count | Kind |
|---|---|---|
| Real | 1 | `owner-sample-prospectus.png` (1218x969). Local only; never uploaded. |
| Synthetic 2-page | 60 | @1x and @2x, light and dark (inverted), borders: 2 px grid, 1 px grid, anti-aliased 1.5 px grid (fractional offset), light-grey hlines only, borderless; margins 0/24/84/160 px; 6 or 12 repeated columns; 6 footer forms; 4 header forms (company+title, Chinese, one-sided, with and without rule); 3 gap geometries each for footer/bar/header spacing; bar with and without darker edges; page B starts with a shaded repeated header row. |
| Synthetic 3-page | 6 (12 breaks) | grid, hlines, borderless; light and dark. |
| Synthetic negatives | 20 | single page + footer (grid, dark @2x, hlines, borderless); single page + footer + trailing bar (grid, borderless); plain table (4 styles); two tables stacked with a 60 px blank (grid, borderless); full-width shaded section banner (grid, borderless); table with a centred `1-1-12` cell (grid, borderless); title line with rule above table (grid, borderless); footnote below table (grid, borderless). |

Synthetic fixtures were drawn by me with the page-gap layout copied from the real sample's measurements (footer, blank, bar, header + rule, blank, table). The detectors were developed and adjusted against these same fixtures (one adjustment after seeing failures, below), so synthetic numbers are optimistic about unseen real documents.

**Real sample truth:** I did not look at the image and did not print its OCR text (it stays private). Truth comes from a numeric row profile: table A ends at row 262 (last border row 258-261), table B starts at 657 (top border 658-661), furniture 322 to 620: footer text (Vision box y=322..342, matched the page-number pattern), grey bar y=464..481 (full-width flat), header text y=587..613, header rule y=617..619. So for approach A on the real sample the truth is partly circular (both come from row profiles); approach B's footer and header boxes are independent confirmation.

## Results

### Real sample (1 image)

| Approach | Band | Verdict | Time |
|---|---|---|---|
| A, profile | [262, 657) path "verticals" | EXACT, 0 false | 5.9 ms |
| B, Vision + profile | [262, 657) | EXACT, 0 false | 300-370 ms warm-ish per process (OCR ~300-366 ms); the very first run on the machine took 7.5 s (cold Vision model load) |
| B with `fast` Vision | [262, 590) | UNDER (leaves the header; 8 boxes found) | 53 ms |

### Synthetic (final detector; `results-fix.tsv`)

| Approach | Set | Bands | EXACT | OVER-INK | UNDER | MISS | False suggestions |
|---|---|---|---|---|---|---|---|
| A | 2-page | 60 | 43 | 16 | 1 | 0 | 4 (in 4 images) |
| A | 3-page | 12 | 9 | 3 (2 of them also UNDER) | 0 additional | 0 | 2 (in 1 image) |
| A | negatives | 20 images | n/a | n/a | n/a | n/a | 4 (in 3 images: stacked tables grid 1; full-width banner grid 1, borderless 2) |
| B | 2-page | 60 | 37 | 19 | 0 | 4 | 0 |
| B | 3-page | 12 | 12 | 0 | 0 | 0 | 0 |
| B | negatives | 20 images | n/a | n/a | n/a | n/a | 0 |


Before the one detector adjustment (bar rows must be >= 6 px; `results-fix-v1.tsv`), A had 18 false suggestions in 6 positive images and 3 in 2 negatives, because the 1-3 px full-width border lines of a full-width table counted as bars. The adjustment was made after seeing those failures on these same fixtures.

### Where each approach fails (counted from the results)

- **Table as wide as the capture (margin 0): 12 of 12 over-cut, both approaches.** Full-width shaded rows (the repeated header row of page B) look like a flat bar and are blanked out of the ink map, so the band bottom lands inside page B's table: B over-cuts by 8 to 17 px, A by 8 to 56 px. This is a real failure mode for edge-to-edge captures. The real sample has 84 px margins.
- **Header without a rule, table with border lines (B, margin > 0): 7 of 10 over-cut, 2 exact, 1 miss.** The table's top border is mistaken for the "header rule" and cut (3 px at @1x, 6 px at @2x: the border thickness). Header rule vs table top border cannot be told apart by geometry alone. With a rule (35 of 38 non-margin-0 cases): 35 exact, 3 miss.
- **Vision recall (B): 4 of 60 two-page breaks missed**, all with plain footers (`1-1-12` twice, `12` twice) at @1x/@2x where the whole page text was barely recognised (e.g. only 4 boxes on one @2x image). `fast` mode is much worse: 26 of 60 missed on 2-page, 5 of 12 on 3-page. Dropping the language list: 14 of 60 missed. Footers `- 3 -`, `Page 2 of 9`, `第 2 页`, `2 / 9` were found in 100% of 48 cases.
- **A, borderless tables (fallback path): clips 3 px of the last text row's descenders at @2x (4 of 6 borderless @2x cases) and over/under-cuts the header (one UNDER).** The "wide row" heuristic for the table bottom is not reliable for text-only tables.
- **A, hlines-only tables:** the fallback finds the bar but also reports extra bands (one false suggestion per image in 4 of 4 margin-0 hlines cases); on the 3-page hlines fixture one band merged both gaps.
- **A, false positives on tables without a break:** two tables stacked with a 60 px blank (grid) and a full-width shaded section banner (grid and borderless). A cannot tell a page break from a legitimate gap or a banner; it needs the footer text. B needs a recognised page number, so it did not fire on any of these.
- **B false positives (0 of 20) rest on the page-number pattern and an "ink below" check.** Not covered: a capture that ends mid-page-gap, a footer that is not a number, a bare number that happens to be centred and isolated (a "12" alone on a line inside a title block). The negative set is small and my own.

### Runtime and memory (this Mac, Vision accurate)

- Per image, whole synthetic batch (86 images, 1218x~400 to 2436x~2300): A median 9.2 ms, max 18.8 ms (2-page); negatives median 1.7 ms. B: 2-page median 196 ms, max 331 ms; 3-page median 262 ms; negatives median 50 ms (little text, fewer boxes). Times include decode + luminance + profile.
- Real image 1218x969: decode+gray 10 ms, profile 5 ms, A total 6 ms, B ~300-370 ms (OCR dominates) when the Vision model is already warm on the machine.
- Peak memory: single real image `/usr/bin/time -l` max RSS 120 MB, peak footprint 124 MB. Whole 86-image batch in one process: max RSS 583 MB, peak footprint 337 MB (includes Vision, up to 2436x2300 images, my naive per-column scans).
- First-ever Vision run on the machine: 7.5 s (cold model load). A cold-start cost for a real feature.

## Recommendation detail

1. If it ships, use it only to pre-place the band: the band stays visible, editable and user-confirmed. Never auto-apply.
2. Approach B finds the right page break in the cases that matter (footer with a number, centred, header with a rule, table with margins) and does not fire on negatives I could build. It is the one worth considering. Approach A on its own would be a cheap sanity check (e.g. "the vertical-border structure is interrupted here"), but false-fires on stacked tables and banners and over-cuts edge-to-edge tables.
3. Whatever the detector says, the over-cut risk (eating a table border) argues for the suggestion to prefer under-cutting: widen the band edges inward by a few px of blank or leave the edge to the user.
4. Vision `accurate` costs ~0.2-0.4 s per image and can fail to see a plain page number. "No suggestion" must be an acceptable and silent outcome.
5. This does not change the spec's rule: selection stays manual; detection stays out of scope until real-capture evidence exists.

## Real captures still needed (I have exactly one)

- More multi-page table screenshots from real documents: Chinese A-share prospectuses with other publishers' layouts, annual reports, brokerage/financial PDFs rendered in different viewers (Preview, Chrome, WeChat reader) with the grey page gap in other shades and sizes.
- Captures where the table runs to the image edges (no margin) and where page B repeats a shaded header row.
- Captures with a tight gap between header text/rule and the table's first row, and headers without a rule.
- Captures with different footers: Roman numerals, "共 N 页", "- 12 -", footers at the left or right, two-line footers, footnotes below the table.
- Dark-mode viewers, retina @2x captures (not only synthetic), and compressed JPEG/HEIC screenshots (the sample and fixtures are lossless PNG).
- Captures with a page break but no grey bar (page-turn viewers) and with no page break (plain long tables), so a real false-positive rate can be stated.
- Three-or-more-page captures.

Nothing here supports a claim of coverage for real documents beyond the single sample.
