# App groups fixtures (#1140)

Used by `scripts/ci/app-groups.test.mjs` and `scripts/ci/app-union.test.mjs`. No native tests were run to create them.

| Fixture | Source | Normalization |
|---|---|---|
| `inventory-f3f411bf.json` | The 1,183 regular test IDs that `app-lane.mjs`'s own inventory helper (the `inventorySource` program, compiled with `xcrun swiftc` as `discoverInventory` does) printed for the `MadoAppTests.xctest` built at `f3f411bfffe3a48070d887de963766572571eae8` (owner-gates build in the `baseline-1142` worktree, 2026-12-18). | Framing lines `APP_LANE_INVENTORY_BEGIN`/`END` removed; one `{kind, id}` row per printed line, in printed order. |
