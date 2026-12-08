# P5-04 export: can Mado write where the user exports? (EDIT-03, #1059)

Date: 2026-12-08. Scope: acceptance bullet 4 of #1059 (spec #1056, ADR-0007, ADR-0020). This is a code and
configuration reading plus package tests. **No device run was made for this note**; every sandbox claim below that
needs a signed build is marked NOT VERIFIED and belongs to the EDIT-03 device acceptance (#1060, #1061).

## What is in place

| Item | Finding | Where |
|---|---|---|
| Entitlement | `com.apple.security.files.user-selected.read-write` is already on; sandbox on; no Full Disk Access. Nothing was added. | `App/Resources/Mado.entitlements` |
| Access Root bookmarks | Created with `.withSecurityScope` only, so a folder granted under the read-write entitlement is writable inside its lease. | `SystemSecurityScope.swift` (`SecurityScopedBookmarkCreation.create`) |
| File Grants | Created with `.securityScopeAllowOnlyReadAccess`: never writable; a copy for a File Grant always goes through the save panel. | same file, `createFileGrant` |
| Roots stored before ADR-020 | Carry the read-only option (#610) and refuse writes (`EPERM`/`EACCES`, typed `permissionDenied`) until re-granted. | ADR-020 Consequences (#690 fix round 1) |
| Re-ask when a root refuses | ⌘S (Annotated Copy today, the edited copy after #1061): one open panel on the root folder; choosing the same folder replaces the stored bookmark (now writable) and retries once; cancel, another folder or a second refusal falls back to the save panel. | `App/CanvasWindowController+Annotate.swift` (`runAnnotatedCopySave`, `annotateRegrant`) |

## What this means for the two export entries

- **「导出…」 (#1060)** always goes through the system save panel. The panel's choice is granted to the process by the
  sandbox for that one path, whether or not the folder is an Access Root, so the export does not depend on root
  writability. `ExportWriter` takes `access: nil` for such a choice (no lease) or the covering root's request when the
  caller has one. When the write is still refused after the panel (read-only volume, locked file, folder permissions),
  `ExportWriter` reports `permissionDenied`, the old file keeps its bytes, and the caller can show the failure and open
  the panel again; the wording and that flow are #1060's.
- **⌘S (#1061)** keeps the Annotated Copy rules: direct write inside a writable Access Root; otherwise, or after a
  refusal, the re-grant and save-panel steps above.

## Temporary file location

`ExportWriter` writes the temporary file into `FileManager.url(for: .itemReplacementDirectory, …, appropriateFor:
destination)` (ADR-007), never next to the destination: a save-panel grant covers only the chosen path, not a sibling
temporary name. The move is `renamex_np(RENAME_EXCL)` for a new name and `replaceItemAt` for an existing file; the
scratch folder is removed on success and on failure (package tests `exportWriterCreatesNewFile`,
`exportWriterFailureAtAnyStepKeepsOldBytes`).

## NOT VERIFIED (needs the signed, sandboxed app)

1. A save-panel replace of an existing other file succeeds under the sandbox (Annotated Copy's panel save of a *new*
   name passed on device, `docs/validation/P-device-20261122-v002.md` row 83; replace was not exercised).
2. A direct write into an Access Root granted under the read-write entitlement.
3. The re-grant of a root stored before ADR-020 (open panel, same folder, retry).
4. A destination on another volume (external disk, network share): `itemReplacementDirectory` then lives on that
   volume, and whether the sandbox lets Mado create it there is unknown.

## Decision

No hard-to-reverse choice was found: no new entitlement, no change to bookmarks, no ADR. The items above go into the
EDIT-03 device acceptance.
