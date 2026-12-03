# Spike #990 report: Cut-out seam alignment, canvas widening, tall-image memory

Source: the spike worker's hand-back text (the worker's Write tool refused to write files); saved here by the delegator. Raw runs, code and local joins are in this directory (`src/`, `tall/`, `out/`). Nothing was committed, pushed or uploaded; the owner sample never left the machine. Machine: Mac mini, 10 cores, 16 GB, Swift 6.3.3 -O; heavy runs under heavy-lock, one at a time.

## 0. What rests on what
- One real capture (owner sample, 1218x969 @1x, CJK): table rows 0-261, footer 322-337, gap bar 464-481, header text 590-610, header rule 617-619, lower table from 657. Both parts at the same x, so the real shift is 0; 4 borders matched in each strip, residual 0.0003 px.
- Non-zero shifts on the real image are artificial (lower part moved by k px, vacated pixels filled white): this proves the rule recovers a known k on real glyphs and borders, nothing about real field offsets.
- Everything else is synthetic (CoreGraphics/CoreText, drawn by the same author as the rule, so blind spots can be shared). Parameters were fixed before run 1; one rule change after run 1 (the through-band chrome filter, added when the unmoving-bars fixture failed); four fixture bugs fixed. No threshold tuned to make a class pass. The numbers are a regression suite, not a field accuracy figure.

## 1. The rule
Per seam the result is `aligned(shift: Int)` (integer px the LOWER part moves right; negative left; 0 valid) or `notAligned(reason)` (parts joined in place, user told).

Constants (image pixels, same at @1x and @2x): ink threshold T=20 (max abs diff over R,G,B,A from strip background); skip=96 blank rows tolerated between seam and table; strip height Hs=240; G=8 (a border must start within 8 rows of the first content row); Lmin=64 minimum vertical run; Wmax=8 widest line; centroid tol 0.75 px; width tol 2 px; minFrac 0.75; spanFrac 0.20; Dmax=max(48, 5% of width) (60 px at 1200 wide, 150 px at 3000); resid 1.0 px.

1. Background: per side, the most frequent exact RGBA over the skip+Hs rows nearest the seam (covers light, dark, transparent, no theme switch).
2. First content row k0: walking away from the seam, the first row with >= 3 ink pixels. None within skip: refuse "no content near the seam". Window = k0..<k0+Hs clamped to the part; shorter than Lmin: refuse "part too short". This refuses a band that keeps footer text or header in the part (the table is no longer adjacent to the seam).
3. Vertical borders: per column, find the first ink row within k0..<k0+G, count the run of ink rows away from the seam (1-row gap tolerated); columns with run >= Lmin are border columns; adjacent border columns (gap <= 1) form one line; groups wider than Wmax dropped. Position = ink-weighted centroid (sub-pixel; handles 1.5-2 px anti-aliased @2x lines); width = number of columns. Glyph strokes never reach 64 px.
4. Drop page chrome: discard a line that continues through >= 90% of the removed band's rows (bands >= 16 rows), measured at x-1..x+1. If lines were discarded and < 2 remain on either side: refuse "only lines that run through the whole band".
5. Candidate shifts: each (line above a, line below b) with |a.x-b.x| <= Dmax gives delta = a.x-b.x. Greedy one-to-one matching with |a.x-b.x-delta| <= tol and width within tol. Best = most matches (ties: smaller |delta|). Runner-up m2 = best count among candidates > 1.5 px away.
6. Accept only if all hold: >= 2 borders each side; m >= 2; m >= 0.75*max(count above, count below); matched lines span >= 20% of width; NOT ambiguous (refuse when m2 >= 2 and m2 >= m-1; a repeated grid shifted by one pitch matches all but one end line); every matched line within 1 px of the integer shift. shift = round(mean(a.x-b.x)); residual <= 0.5 px; no resampling.

Accumulation: each seam is measured from the original source rows next to it, independent of earlier shifts. d_i = seam shift if aligned else 0; S_0 = 0, S_i = S_(i-1)+d_i, so every part is relative to the first. An unaligned seam keeps its lower part at the same sideways offset as the part above. "Reset shift" = d_i = 0. Synthetic 3-page, 5 offset pairs: cumulative offset exact 5/5 (e.g. (5,7) gives 0,-5,-12; (30,-45) gives 0,-30,15); an unaligned middle seam stayed in place (0,-8,-8) while seam 1 stayed aligned.

Canvas width: output width = source width + (max S - min S); part i drawn at x = S_i - min S; nothing cropped; first part at x=0 unless some S_i is negative. Measured 1212, 1245, 1240 for a 1200 source; worst-case growth n*Dmax.

Fill of the freed area: per part and per exposed side, sample the part's own outermost source column over its rows; if >= 90% of rows share one exact RGBA, fill with it (transparent stays transparent, dark stays dark); else replicate the edge column per row. Measured on light, dark, transparent synthetic pages: 166,722 freed pixels, 0 differing from the page background. Re-measuring the seam on the composed output gave identical border positions in 12/12 joins. The per-row replicate branch is implemented but untested.

## 2. Fixtures and counts (502 cases, final run)
Hit = aligned with the constructed shift; Miss = refused when a shift was expected; False = accepted with a wrong shift, or accepted when refusal was expected. Zero lucky accepts.

| class | source | n | result |
|---|---|---|---|
| A1: 4 line styles x light/dark/transparent x 3- and 6-column x 11 shifts (-60..+60) | synthetic | 264 | 264 hit |
| A2 sloppy band margins | synthetic | 27 | 27 hit |
| A3 zebra rows | synthetic | 6 | 6 hit |
| A4 page margin rules present | synthetic | 4 | 4 hit |
| A5 three pages (per seam) | synthetic | 10 | 10 hit |
| A6 repeated grid pitch 130/200 | synthetic | 6 | 6 hit |
| A7 unmoving full-height bars | synthetic | 4 | 4 hit |
| A8 borderless, page rules and logo only | synthetic | 3 | 3 hit |
| S1 low-contrast borders (grey 0.55/0.8/0.9/0.95) | synthetic | 8 | 6 hit, 2 miss |
| S2 noise +-3/6/12 | synthetic | 9 | 9 hit |
| S4 outer border only | synthetic | 2 | 2 hit |
| R1 REAL, table adjacent, shift 0 | real | 20 | 20 hit |
| R2 REAL, lower part artificially shifted k=-60..55 | real, artificial shift | 13 | 13 hit |
| **expected aligned total** | | 376 | **374 hit, 2 miss, 0 false** |
| M1 repeated grid pitch 24..60 | synthetic | 32 | 32 refused |
| M2 repeated grid, lower lost first border | synthetic | 4 | 4 refused |
| N1-N4 borderless / horizontal rules only / plain text one side | synthetic | 24 | 24 refused |
| N5, N6 footer kept above / header kept below | synthetic | 6 | 6 refused |
| N8 true shift beyond Dmax | synthetic | 8 | 8 refused |
| N9 only unmoving bars | synthetic | 4 | 4 refused |
| S3 dashed borders | synthetic | 2 | 2 refused |
| S5-S7 narrow table, 60 px borderless text, borderless @2x | synthetic | 6 | 6 refused |
| R1 REAL, table not adjacent | real | 36 | 36 refused |
| R3 REAL, shifted beyond Dmax | real, artificial | 4 | 4 refused |
| **expected refuse total** | | 126 | **126 correct, 0 false** |

Real-image cases 73 of 502; synthetic 429. Real image is @1x only; @2x, dark, transparent are synthetic only. The 2 misses are S1 grey 0.95 (13/255 vs T=20). Repeated grids: 36/36 refused; pitch 130/200 (beyond Dmax) aligns, so the limit is geometric. Refusal reasons seen: fewer than 2 borders 72, ambiguous 30, only 1 border matched 10, borders too close 8, only page-wide lines 4, no pair within max shift 4. One seam measurement on a 3000 px wide image ~14 ms (-O, single thread); depends on width, not height.

## 3. Findings that change the design
- A sloppy band edge is the main refusal cause on the real sample, and refusal is right: keeping the footer text above the seam, or the header text/rule below it, moves the borders away from the band edge (36/36 refused). The adjust step should keep footer, gap and header inside the band; the "not aligned" message could say the borders are not next to the band edge.
- A Cut-out inside one page is reported "not aligned": borders that really continue through the band are discarded by the chrome rule, so the message is misleading even though shift 0 is correct. Open product decision: a third result "no shift needed, borders continue" (not implemented; indistinguishable from unmoving scrollbars by pixels alone).
- Do not search beyond ~5% of width (repeated grids alias); larger true shifts are refused, the safe outcome. The join is integer, residual <= 0.5 px.

## 4. Tall-capture rendering (synthetic PNGs, ImageIO decode; recipe: 3 bands of 500 rows at 20/50/80%, shifts +12/-7/+20, canvas +25; each row one process under /usr/bin/time -l; strip height 512)
3000 x 40000 (decoded source baseline 461 MB footprint, decode 316 ms):

| operation | peak footprint | max RSS | time ms |
|---|---|---|---|
| ImageIO thumbnail of unedited source (baseline) | 461 MB | 492 MB | 440 |
| fit-to-window preview, full intermediate | 1038 MB | 1717 MB | 307 |
| fit-to-window preview, strips | 475 MB | 585 MB | 189 |
| fit-width 1440x18327 preview, full intermediate | 1138 MB | 2008 MB | 354 |
| fit-width preview, strips | 577 MB | 707 MB | 360 |
| 100% viewport 2880x1800, full then crop | 1037 MB | 1402 MB | 125 |
| 100% viewport, visible rows only | 495 MB | 558 MB | **8** |
| PNG export, full intermediate | 1037 MB | 1807 MB | 758 |
| PNG export, streamed provider | 911 MB | 1108 MB | 761 |

Other sizes (footprint / max RSS / time; full intermediate vs strips-visible-streamed): 3000x20000 (decoded 232 MB): fit-width 557/979/155 vs 295/416/166; viewport 509/709/57 vs 266/325/8; export 509/884/361 vs 452/633/358. 1500x10000 (decoded 60 MB): fit-width 191/305/52 vs 112/202/76; viewport 124/188/25 vs 77/111/4; export 124/218/89 vs 112/171/89. Strip height sweep (40000 rows, fit-width): 64/128/256/512/1024/2048 gives footprint 565/569/570/577/587/611 MB, max RSS 595/613/643/707/822/1058 MB, time flat ~350-390 ms.

Checks: the 100% viewport render and the full-resolution export are pixel-identical between strip/stream and full (0 differing samples). A downscaled preview built from strips is NOT identical to the whole-image downscale (about 6-8% of samples differ by > 8/255, max ~110-145) at every strip height, even at an exact 0.5 scale; a single strip covering the whole image matches exactly, so it is Core Graphics scaling on partial images (cause not found).

Conclusions: the full intermediate costs ~570-680 MB more than the decoded source at 40000 rows and ~3x the source in max RSS; strips and visible-region rendering stay within +15 to +120 MB. Per-drag-frame work is realistic only for the visible region (8 ms for 2880x1800 at 3000x40000). The streamed PNG encoder saves only ~100-130 MB (11-18%): ImageIO appears to pull the whole image, so export still needs about source + output. PNG decode dominates the baseline; how Mado's viewer holds large images today was not read.

Recommended budgets (derived from the numbers, not measured thresholds): drag/adjust frames render only the visible viewport from source rows, no joined bitmap, target <= one 60 Hz frame (16 ms; measured 8 ms). Preview step: visible region in 256-512 row strips, working set <= ~150 MB above the decoded source (measured +14 to +116 MB); avoid whole-image downscaled previews of tall joined images (200-360 ms at 40000 rows, non-identical pixels). Export and Recognise upload: the 100% path is exact; plan peak = source + joined bitmap (~0.9-1.0 GB footprint, 1.1-2.0 GB max RSS at 3000x40000); gate or warn on width x height x 4. The first ticket records its own number on a real tall capture (these are synthetic, highly compressible PNGs).

## 5. Open risks
1. One real capture only: @1x, CJK, shift 0; no real @2x, non-zero offset, dark or transparent capture. 2. Borders fainter than 20/255 (light-grey web borders) are not found (seam refused); lowering T untested. 3. Not measured on real data: dashed (refused in synthetic), double or thick-thin borders, rounded corners, merged cells with < 2 matched borders, tables < 64 px next to the seam, shaded header rows at the seam. 4. Page-edge shadows stopping at the page gap are not handled by the through-band rule. 5. JPEG only simulated with uniform noise. 6. The ambiguity rule is geometric; a grid with pitch above Dmax and a true offset near Dmax could still alias. 7. Unaligned middle seams tested once, synthetically. 8. Strip-downscaled previews differ from whole-image downscales (cause unknown). 9. The fill replicate branch is not exercised. 10. Rotation and flip untested (the rule works on the oriented image). 11. Memory results are for synthetic PNG with default ImageIO decode; JPEG/HEIC/TIFF or other decode policies may differ; no GUI or sandbox effects measured.

## 6. Real captures still needed
More multi-page screenshots with a real non-zero sideways offset at @1x and @2x, light and dark; PDF-viewer captures with a scrollbar, a sidebar edge and page-edge shadows in the gap; tables with thick or double outer borders, merged cells, shaded header rows, faint grey grids, dashed or borderless columns, a one-row remnant on one side of the seam; three or more pages with band edges placed by a real user; JPEG captures and a real very tall capture (20,000 px and above) for the memory number; a capture where the footer sits right on the table and one where the header rule touches the table.
