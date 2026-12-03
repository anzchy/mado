# Blind review of spikes #989 and #990 by Agy (2026-12-03)

Agy read only the two reports (no tools, no repo access, no fixtures); its own list of what it could not check is at the top. Prompt and raw output: `~/.mado/herdr/auditor/spike-reports/`. The delegator has not verified its claims; they are inputs for the second spike round and the implementing tickets (#992, #996).

**Unchecked (blind review from report text only):**
I could not inspect source files (`src/gen.swift`, `src/det/det.swift`, `src/det/main.swift`, #990 `src/` and `tall/`), raw output files (`results-fix.tsv`, `results-fix-v1.tsv`, `time-fix*.txt`), `manifest.json`, any synthetic or real PNG (`owner-sample-prospectus.png`), or Mado's existing image-decoding, color-management, and tiling code.

---

### 1. Methodology & Where Numbers Could Mislead

* **High — Single real sample (`N=1`) across both spikes:** Both #989 and #990 rely on one @1x, lossless PNG, 84 px-margin, CJK capture with a true `0 px` shift. In #990, non-zero shifts (R2/R3) were created by translating the lower slice and filling vacated pixels white—testing only synthetic translation recovery, not real PDF-viewer offsets, @2x rendering, JPEG compression, or real backgrounds.
* **High — Same-author synthetic fixtures & post-failure tuning:**
  * In #989, synthetic layouts were modeled on that single sample, and Approach A's `>= 6 px` bar rule was tuned directly after `results-fix-v1.tsv` failures on the same fixture set.
  * In #990, the through-band chrome rule was added after run 1 failed on unmoving bars, and four fixture bugs were fixed. The 374/376 and 126/126 totals are a regression check, not a field accuracy rate.
* **High — Circular ground truth (#989):** On `owner-sample-prospectus.png`, the author did not view the image and derived ground truth (`[262, 657)`) from a numeric row profile. Because Approach A also operates on row profiles, A's "EXACT" result on the real image is circular.
* **Medium — Unverified code branches & synthetic memory:** #990's per-row edge-replicate fill branch is unexecuted. Tall-image timings and RSS/footprint numbers use synthetic, highly compressible PNGs under default ImageIO decoding, excluding JPEG/HEIC, real dense content, UI/AppKit overhead, and Mado's live viewer memory.
* **Low — Amortized Vision cost (#989):** Reporting 196–370 ms warm Vision times obscures the 7.5 s cold model-load latency a user will hit on first use.

---

### 2. #990 Alignment Rule: Weaknesses, Fragile Constants, Trade-offs, Better Ideas

#### Weaknesses & Failure Modes on Real Documents
* **High — @1x pixel constants fail at @2x and on short fragments:** `Lmin=64`, `Wmax=8`, `skip=96`, `Hs=240`, `G=8`, `tol=0.75 px`, `resid <= 0.5 px`, and `Dmax=max(48, 5% width)` are raw image pixels, not density-independent points.
  * At @2x, `64 px` is 32 pt (~1–2 rows), allowing tall vertical strokes or UI chrome to approach `Lmin`, while a 2 pt double border or thick outer rule (4–8+ px) can bridge `gap <= 1` and exceed `Wmax=8`, getting dropped.
  * At @1x, `Lmin=64` is ~0.9 inches, rejecting valid short table fragments near a seam.
* **High — Exact RGBA background & `T=20` break on real formats and styles:**
  * *JPEG/HEIC ringing & gradients:* Exact RGBA frequency fails when compression noise or subtle background gradients prevent a single exact mode; similarly, the `>= 90%` exact RGBA fill check will unexpectedly fall back to the untested per-row replicate path. Halos around high-contrast text/rules often exceed `T=20`, widening lines past `Wmax=8` or triggering `k0` (`>= 3` ink pixels) early.
  * *Faint borders:* Contrast `< 20/255` (e.g., S1 grey `0.95` = `13/255`) is already missed.
* **High — Contiguous run (`G=8`, 1-row gap) fails on merged cells, shaded headers, and dashed rules:**
  * *Merged cells:* Interior column dividers starting > 8 rows after `k0` (below a merged title/header row) are missed, dropping matched count below `minFrac=0.75` or `< 2`.
  * *Shaded repeated headers:* A dark/colored header band next to the seam shifts local contrast against the strip's mode background, triggering `k0` across the whole width or merging adjacent border columns past `Wmax=8`.
  * *Dashed/dotted borders:* Already 2/2 refused (S3) because a 1-row gap tolerance cannot cross multi-pixel dashes.
* **High — Through-band chrome filter vs. real viewer chrome:** Discarding lines continuing across `>= 90%` of the band (`x-1..x+1`) fails on page-edge drop shadows (stop at the gap), scrollbar thumbs (present in only one page or interrupted by the gap), and rounded corners.
* **Medium — `k0` fragility & greedy matching:** A single 3 px noise speck or footer/header remnant within `skip=96` fixes `k0` prematurely, putting real borders outside `k0..<k0+G`. Double borders separated by `>= 2 px` produce close line pairs that greedy 1-to-1 matching can cross-match if one hairline drops out.
* **Low — `Dmax = max(48, 5% width)`:** Fails if a user crops tightly around a table whose two halves are offset by > 5% of crop width.

#### Fragile Constants (Ranked)
1. **High:** `Lmin=64`, `Wmax=8`, `G=8`, `skip=96` (unscaled pixels; break across `@1x`/`@2x`, merged headers, short tables).
2. **High:** Exact RGBA mode + `T=20` (breaks on faint borders, JPEG noise, gradients, shaded headers).
3. **Medium:** `tol=0.75 px` / `resid <= 0.5 px` (half as tolerant at `@2x`), `minFrac=0.75` (fragile when one side has merged cells).
4. **Low:** `Dmax=max(48, 5% width)`.

#### Is "Integer Shift, Refuse When Ambiguous" the Right Trade-off?
* **High — Yes.** Integer shifts prevent sub-pixel resampling blur on 1 px / @2x rules and glyph stems. Refusing ambiguous shifts (`m2 >= m - 1`) is necessary because a 1-pitch shift on a repeated grid silently misaligns data columns.

#### Better Ideas
* **High — 1D column edge-energy cross-correlation:** Replace binary `T=20` + `Lmin=64` contiguous runs with a per-column vertical edge/gradient energy profile (e.g., `median` or clipped mean over `Hs` rows of `|I[x] - I[x-1]|` or local-row-background difference). This survives dashed borders, faint rules, shaded header rows, and JPEG noise. Normalized cross-correlation over `[-Dmax, +Dmax]` gives the shift peak and peak-vs-runner-up ambiguity directly from the correlation curve.
* **Medium — Second-signal confirmation:** When borders are faint/borderless or a repeated grid is near-ambiguous, verify the candidate shift against text-column alignment (left/right edges of ink runs or Vision word boxes near the seam).
* **Low — Scale-aware parameters & background tolerance:** Quantize/bin RGBA (or use per-row median luminance) instead of exact RGBA equality, and scale spatial constants by DPI/backing scale or estimated row height.

---

### 3. Distinguishing "No Shift Needed, Borders Continue" from Scrollbars / Sidebars

* **High — Why pixel continuity alone fails:** An intra-page cut through one continuous table and an unmoving full-height scrollbar/sidebar both produce vertical lines across `>= 90%` of the removed band at the same `x`.
* **High — Spatial + structural + in-band separation rule:**
  1. **Outer-edge exemption (scrollbars/window borders):** Vertical lines within the outer margin (e.g., outer ~5% or `<= 24 pt` from left/right capture edges) are chrome if interior borders terminate at the band; drop those outer lines and align the interior borders instead.
  2. **Interior continuation + in-band table content (true continuous table):** Emit `"no shift needed, borders continue"` only when `>= 2` *interior* borders (spanning well inside the outer frame) run continuously through the band **and** the band itself contains horizontal grid lines or cell text spanning between those continuing verticals (proving the cut is inside a table, not across a blank page gap/footer).
* **Medium — Fallback when only 2 outer borders continue with an empty/chrome band:** Report `"not aligned"` (likely unmoving page/window borders around non-table or borderless content) rather than claiming table borders continue.

---

### 4. Memory and Rendering Plan & Strip-Downscale Mismatch

#### Risks in the Plan
* **High — Export/upload OOM peak on @2x tall captures:** Measured streamed PNG export still takes `911 MB` footprint / `1108 MB` RSS at `3000x40000` (source + output + ImageIO internal buffer). On `@2x` captures (e.g., `2880x60000+`), keeping the UI source image, full intermediate, or Vision upload buffer live simultaneously risks memory pressure/swap. Needs a pixel/memory cap, releasing preview caches before export, or backing export from disk/re-decode if needed.
* **High — Unchecked viewer integration & color/orientation state:** How Mado holds large images today was not checked. Color space (Display P3 vs sRGB), 16-bit depth, and EXIF rotation/flip were untested; visible-region drag rendering and final export must share exact color-space and scale transforms to avoid color shifts or snapping.
* **Medium — Strip preview latency during interaction:** Strip fit-width takes 189–360 ms at `40000` rows. Triggering it during drag will blow the 16 ms budget; only the 8 ms visible-viewport renderer can run per drag frame, with any zoomed-out preview debounced off the main thread.

#### Strip-Downscale Pixel Mismatch: Cause & Safe Approach
* **High — Likely cause:** Multi-tap resampling filter truncation at strip boundaries plus non-integer source-to-destination row alignment. Core Graphics interpolation kernels read neighboring source rows above and below each destination row; when fed an isolated `512`-row strip, CG clamps at the strip's top/bottom edges instead of sampling across the seam into adjacent strips. In addition, if strip boundaries or cut seams do not land on exact multiples of `1 / scale`, CG introduces sub-pixel phase offsets per strip, explaining why 6–8% of samples differ by `> 8/255` (up to `110–145` on thin 1–2 px rules) even at `0.5` scale.
* **High — Safe approach:**
  * **Option A (preferred for interactive preview):** Do not downscale strip-by-strip. Compose only the visible viewport's unscaled source rows (aligned to destination-pixel bounds) into a small temporary buffer and downscale that single buffer once—zero strip boundaries.
  * **Option B (if full-height downscaled strips are needed):** Compute destination strip row ranges `[y_out_0, y_out_1)` on an exact destination grid, compose the corresponding source rows **plus an overlap halo** of `>= 8–16` source rows (or `ceil(kernelRadius / scale)`) above and below from adjacent source/cut-mapped rows, downscale the padded strip, and crop out only the interior destination rows.

---

### 5. #989 Verdict (Suggestion Only, Never Auto-Apply)

* **High — Agree strongly on never auto-applying:** Even on same-author synthetic fixtures, Approach B over-cuts table borders in 19/60 2-page cases (32%) and fails 12/12 on margin-0 tables with repeated shaded headers. Silently deleting table rows/borders is unacceptable.
* **High — Better product & technical alternative:**
  1. **Ship V1 manual-only:** Do not ship auto-detection until tested on a real multi-publisher capture set; this matches the spec and avoids the 7.5 s cold Vision load and 300 ms latency in V1.
  2. **If auto-suggest is built later, flip to under-cutting + signal fusion:**
     * Keep suggested band edges *inside* blank space (`2–4 px` away from table ink, or bounded by footer top / header rule bottom) so errors leave slack rather than eating table borders.
     * Combine A + B: use Vision OCR (async, on-demand) to identify footer/header furniture, and use A's vertical-border interruption only as a structural cross-check so shaded headers aren't mistaken for page-gap bars and stacked tables aren't mistaken for breaks.

---

### 6. Additional Test Fixtures / Real Captures (Priority Order)

1. **High (P1) — Real multi-page captures with true non-zero sideways shifts:** `@1x` and `@2x`, light and dark mode, across Preview, Chrome, and WeChat/WPS/Word PDF exports, including margin-0 (edge-to-edge) tables and varied gap bars/no-bar page turns.
2. **High (P2) — Real lossy & hard-border captures:** JPEG/HEIC screenshots (real compression ringing), faint grey web borders (`< 20/255`), double/thick-thin outer borders, dashed/dotted grids, merged header/cell rows at the seam, shaded repeated headers, and short (`< 64 px`) table segments.
3. **High (P3) — Real PDF-viewer chrome & negative/continuous-border captures:** Scrollbars, left/right sidebars, page-edge shadows stopping at the gap, intra-page cuts (continuous borders with in-band table content), stacked tables, and single-page tables with footers/footnotes/section banners.
4. **Medium (P4) — Real tall captures (`20,000–60,000 px`) & human-placed bands:** Dense real captures (PNG + JPEG/HEIC) to measure true memory/decode/export peaks, plus 3+ page captures with human-selected bands (including sloppy footer/header remnants and mixed aligned/unaligned seams).
5. **Low (P5) — Color, orientation, and background-fill edge cases:** Rotated/flipped images, Display P3 / transparent captures, and gradient/textured backgrounds to exercise the untested per-row replicate fill branch.

---

### Three Changes to Make First

1. **Replace #990's `T=20` / `Lmin=64` / exact-RGBA detector with scale-aware column edge-energy cross-correlation:** Fixes `@1x`/`@2x` pixel-constant fragility, faint/dashed borders, merged-cell gaps, shaded headers, and JPEG noise sensitivity in one pass.
2. **Fix the strip-downscale mismatch and separate chrome from continuous tables before UI integration:** Add halo-padded source strips (or viewport-only composition) for rendering, and restrict `"borders continue"` to interior borders with in-band table content while exempting outer-margin chrome.
3. **Keep V1 manual-only (defer #989) and assemble a 20–30 capture real-document test set first:** Avoids shipping a brittle 32%-overcut / 7.5 s cold-start detector and replaces the `N=1` real-sample blind spot with real `@2x`, JPEG, PDF-viewer, and non-zero-offset ground truth before finalizing thresholds.
