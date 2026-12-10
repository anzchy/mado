# P5-04 export write access: implementation notes (EDIT-03, #1059)

Date: 2026-12-08, revised 2026-12-09 (fix round 1). Scope: acceptance bullet 4 of #1059 (spec #1056, ADR-0007,
ADR-0020). These are implementation notes: a reading of the code and configuration plus package tests.
**No signed-device run was made for these notes.** Whether Access Roots are writable under the sandbox is
**not verified**; the signed-build checks that would verify it are listed at the end for the EDIT-03 device
acceptance ticket (#1062).

## What the code and configuration say

| Item | Reading (not a device result) | Where |
|---|---|---|
| Entitlement | `com.apple.security.files.user-selected.read-write` is already on; sandbox on; no Full Disk Access. Nothing was added. | `App/Resources/Mado.entitlements` |
| Access Root bookmarks | Created with `.withSecurityScope` only (no read-only option), so the code expects a folder granted under the read-write entitlement to be writable inside its lease. | `SystemSecurityScope.swift` (`SecurityScopedBookmarkCreation.create`) |
| File Grants | Created with `.securityScopeAllowOnlyReadAccess`, so the code treats them as never writable; a copy for a File Grant always goes through the save panel. | same file, `createFileGrant` |
| Roots stored before ADR-020 | Carry the read-only option (#610); ADR-020 expects them to refuse writes (`EPERM`/`EACCES`, typed `permissionDenied`) until re-granted. | ADR-020 Consequences (#690 fix round 1) |
| Re-ask when a root refuses | ⌘S (Annotated Copy today, the edited copy after #1061): one open panel on the root folder; choosing the same folder replaces the stored bookmark and retries once; cancel, another folder or a second refusal falls back to the save panel. | `App/CanvasWindowController+Annotate.swift` (`runAnnotatedCopySave`, `annotateRegrant`) |

## What this means for the two export entries (expected, not verified)

- **「导出…」 (#1060)** always goes through the system save panel. The expectation, from the read-write entitlement
  and the save panel's documented behaviour, is that the sandbox grants the chosen path to the process whether or not
  the folder is an Access Root, so the export should not depend on root writability. This is an inference; see
  checks 1 and 5 below. The caller passes `access: nil` for such a choice (no lease) or the covering root's request
  when it has one, and `intent: .create` for a new name or `ExportWriteIntent.replacing(url)` when the panel
  confirmed replacing an existing file. When the write is refused (read-only volume, locked file, folder
  permissions), `ExportWriter` reports `permissionDenied`, the old file keeps its bytes, and the caller can show the
  failure and open the panel again; the wording and that flow are #1060's.
- **⌘S (#1061)** keeps the Annotated Copy rules: direct write inside a writable Access Root; otherwise, or after a
  refusal, the re-grant and save-panel steps above.

## Temporary file and move

`ExportWriter` writes the temporary file into `FileManager.url(for: .itemReplacementDirectory, …, appropriateFor:
destination)` (ADR-007), never next to the destination: a save-panel grant covers only the chosen path, not a sibling
temporary name. After the last suspension point the writer resolves the destination folder with `realpath`, checks
again that the destination is not the source or a folder and still matches the intent, checks cancellation, then
moves: `renamex_np(RENAME_EXCL)` for `.create` (a file that appeared under the name is left alone, `targetExists`),
`renamex_np(RENAME_SWAP)` for `.replace` with a check that the entry moved out is the confirmed one (otherwise it is
swapped back, `targetChanged`). There is no pathname-only replacement: on a volume that cannot swap (`ENOTSUP`,
`EINVAL`) a replace fails with `writeFailed` and the destination is left as it is. The scratch folder is removed on
success and on failure. Package tests: `exportWriterCreatesNewFile`,
`exportWriterFailureAtAnyStepKeepsOldBytes`, `exportWriterRealOperationFailuresKeepOldBytes`,
`exportWriterCreateNeverReplacesArrivingFile`, `exportWriterReplaceVerifiesTheEntryItMovedOut`,
`exportWriterParentSymlinkSwapAtMoveIsRefused`, `exportWriterSwapUnavailableRefusesReplaceAndKeepsDestination`.

## NOT VERIFIED (needs the signed, sandboxed app)

1. A save-panel replace of an existing other file succeeds under the sandbox, including `RENAME_SWAP` between the
   item-replacement directory and the chosen path (Annotated Copy's panel save of a *new* name passed on device,
   `docs/validation/P-device-20261122-v002.md` row 83; replace was not exercised).
2. A direct write into an Access Root granted under the read-write entitlement (a newly granted root).
3. A root stored before ADR-020 (read-only bookmark): the write is refused, and the re-grant (open panel, same
   folder, retry) then succeeds.
4. A destination on another volume (external disk, network share): `itemReplacementDirectory` then lives on that
   volume, and whether the sandbox lets Mado create it there is unknown. Which volumes refuse `RENAME_SWAP` (a
   replace there fails with `writeFailed`, destination unchanged) is not known; the refusal is tested only with an
   injected `ENOTSUP`/`EINVAL`.
5. The checks `ExportWriter` runs before taking a lease (`stat`/`lstat` of the destination and its folder, `realpath`,
   alias resolution, the source's `stat`) behave the same under the sandbox for a save-panel choice and for an
   Access Root destination outside a held lease.

## Device checks for #1062 (copy into the device acceptance ticket)

Signed, sandboxed build; record the run ID and the result of each line. These verify the expectations above; until
then they stay NOT VERIFIED.

- [ ] **Newly writable root.** Add a folder as an Access Root in this build; export (⌘S path once #1061 lands, or the
      Annotated Copy ⌘S today) into it without a save panel. Expect the file written, no prompt, the source unchanged.
- [ ] **Previously stored read-only root.** With a root bookmark stored before ADR-020 (read-only option), export into
      it. Expect the write refused (`permissionDenied`), the folder unchanged, no temporary file left.
- [ ] **Refusal and re-ask.** After that refusal, expect one open panel on the root folder. Choose the same folder:
      expect the bookmark replaced and the retry to write the file. Repeat and cancel (or choose another folder):
      expect the save-panel fallback.
- [ ] **Save-panel replace.** 「导出…」 onto an existing other file, confirm replace in the panel. Expect the file
      replaced with the new bytes, nothing left beside it.
- [ ] **Save-panel new name outside any root.** 「导出…」 to a new name in a folder that is not an Access Root. Expect
      the file written.
- [ ] **Other volume.** Repeat the save-panel replace on an external disk or network share. Record whether it writes
      and whether anything is left on that volume.

## Decision

No hard-to-reverse choice was found: no new entitlement, no change to bookmarks, no ADR.
