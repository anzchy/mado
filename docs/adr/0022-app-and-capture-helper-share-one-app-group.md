---
status: proposed
date: 2026-11-23
---

# ADR-022: The app and the Capture helper share one App Group

[ADR-018](0018-capture-helper-embedded-accessory-process.md) embeds the Capture helper as a separate sandboxed app. [ADR-021](0021-capture-helper-owns-the-capture-folder-chooser.md) keeps the Capture Folder state in "the App Group defaults": the helper's bookmark, the display path and the fallback flag. Mado reads the display path and the flag for Settings › 截图, and both processes read the Capture Bar switch and the after-Capture choices there. No ADR named the entitlement that makes this possible. The release entitlement gate did not know it either, so `mado-v0.0.2-rc.1` failed with `unexpected entitlement com.apple.security.application-groups` (#854).

## Decision

- **One App Group, the same in both targets:** `com.apple.security.application-groups = ["GRT84NAK4T.io.github.anzchy.mado.capture"]`. It is set in `App/Resources/Mado.entitlements` and in `App/CaptureHelper/CaptureHelper.entitlements`. It is team-prefixed, so it needs no provisioning profile for Developer ID distribution.
- **What it is for** (`CaptureBarIdentity.appGroupID`):
  - **The shared `UserDefaults` suite.** It holds the Capture Bar switch, the permission state, the shortcut bindings, the after-Capture choices, the Capture Folder record and the #694 Annotate hand-off record. Darwin notifications tell the other process to read it again.
  - **The shared group container.** It holds two files: the helper's single-instance lock file (one helper for every copy), and the Annotate hand-off JSON file that backs up the defaults record (#694 fix1).
- **The release gate checks it exactly.** `scripts/release/check-entitlements.mjs` accepts the key only as an array of exactly that one group. Any other group, an extra group, an empty array or a non-array fails, and so does a missing key, because the helper hand-off needs it. This holds in release and in debug.

## Why this is not a sandbox bypass

- Both apps stay sandboxed. The group gives no access to user files, folders or other apps' data: it adds only a container that these two apps share.
- File access is unchanged. Mado still opens images only through user-granted Access Roots and File Grants (ADR-008, ADR-011). The helper writes only to ~/Downloads (ADR-018) or to the folder the user picked in its own open panel (ADR-021).
- The shared defaults and container hold settings, a display path, flags, a lock file, the hand-off record and the helper's own app-scoped bookmark, which Mado cannot resolve (ADR-021). No security-scoped access is passed between the processes through the group.

## Considered options

- **No shared container; pass state over XPC or Darwin notifications only.** The helper must read the switch at login before Mado runs, so it needs persisted shared state. Rejected.
- **A `group.`-prefixed App Group.** On macOS that form is tied to a provisioning profile; the team-prefixed form is not, which fits Developer ID distribution without profiles. Rejected.

## Consequences

- The entitlement gate's decided set grows from five keys to six (sandbox, user-selected read-write, app-scope bookmarks, network.client, the Sparkle mach-lookup pair, the App Group). Its tests pin the exact value.
- The helper's own entitlements (Downloads read-write, user-selected read-write, app-scope bookmarks, the App Group) are not yet checked by the release workflow (#854).
- Changing the group identifier changes where both apps read their shared settings. It needs a migration and a new ADR.

## Amendment 2026-11-29: the Recognise Table hand-off (#878)

截图并识别表格 (Capture and Recognise Table) is run by Mado, because the helper has no network access and cannot read Mado's keychain. The helper passes the request to Mado through the shared group container. The container therefore also holds **one request file**, `captureTableRequest.json`, and **its lock file**, `captureTableRequest.lock`, next to the two files listed above.

- **The payload.** The JSON record holds one request: its kind (`setup`, asking Mado to check Recognise Table's setup before the region selection; or `image`), its creation time, a nonce, and for an `image` request the PNG of the selected region inside the same record. With one file, an image can never be paired with another request. Every write and every take holds an exclusive `flock` on the lock file, so one request is taken once, even when two copies of Mado share the group (a development and a release build). A take empties the file in place under the lock. Like the other Capture files, it is never deleted (#684).
- **Retention.** A captured region stays in the group container only until Mado takes it, until the helper finds it cannot reach Mado, or until its 60-second freshness ends, whichever comes first. The helper empties its own request by nonce on a failure and when the 60 seconds are up. It also sweeps a stale, future-dated or unreadable request when it launches. Mado empties every request it reads, and honours only one that is at most 60 seconds old. After the take, the region exists in Mado's memory for the run, and in the helper's memory under the rule in the #879 addition below. It goes to a service only through Recognise Table's consent and the existing `HTTPDestination` guard (ADR-0019).
- **No new entitlement.** This uses the same App Group and the same container that both targets already have. The entitlement gate's decided set does not change. Neither app gains access to user files, folders or another app's data, and no security-scoped access passes between them. The region's pixels are ones the user selected for this purpose with the helper's own Screen Recording permission (ADR-0018); from #879 also a whole capture or a text panel's original, which the user captured the same way and then sent with its own button (see the addition below).

### Addition 2026-11-29: other images on the same path (#879)

- **What else is sent.** The Capture Thumbnail's 识别表格 sends that whole capture, and the recognised-text panel's 按表格重新识别 sends that recognition's original. Both go as the same `image` request, in the same record under the same lock, with the retention rule above. The helper launches a Mado that is not running in the background with the hand-off argument, as for a `setup` request.
- **The helper's memory.** For Recognise Text Only on a capture run's result, the helper keeps at most two images it has sent, each tied to its request's nonce: the image of the request that Mado's latest capture run started on, and the newest one sent. An image goes when Recognise Text Only takes it, when its send fails, when a later send replaces it (unless it is the run's), or when the helper quits. It is never written to a file. Recognise Text Only recognises only the held image whose nonce Mado names, never another request's image.
- **The claim.** Mado names that request in the group's shared defaults: `captureTableTextOnlyClaim` holds the nonce of the request its latest capture run started on, a random UUID with no image, path or user data. It is replaced when the next run starts.

Consequence: the list of what the group container holds now has three entries: the helper's lock, the Annotate hand-off file, and the Recognise Table request with its lock. A future payload in the group needs its own amendment, which states its retention rule.

### Addition 2026-12-01: the app the user was in (#973)

- **What else is sent.** The request record also carries an optional `frontApp`: the bundle identifier and process ID of the app that was frontmost when the user started the capture (never Mado, never the helper, never a non-regular app). The helper takes it so that, when the dialog ends with no result, Mado can give the front back to that app, including when Mado was not running and was launched by the hand-off. A request without it still decodes.
- **Retention.** It is part of the request record and follows that record's retention rule above: it goes when Mado takes the request, when the helper empties it by nonce, or when its 60-second freshness ends. It holds no image, path, window title or user data, and neither app writes it to a log: the host's log lines name only a role (mado, helper, background, other, none) and booleans.
- **No new entitlement.** The same group and container; nothing else changes.

### Addition 2026-12-09: bind Text Only to the Mado instance (#962)

Two live Mado copies can accept separate image requests while the one Capture helper holds both images. Each receiver now creates a random owner UUID for its lifetime. On accepting an image it writes `captureTableTextOnlyClaim.v2.<nonce>` with that owner and an `accepted` state; a later accepted run in the same receiver removes its earlier unrequested record. Closing or cancelling a run removes its unrequested record, while an already `requested` action survives replacement until the helper takes it or expires its held image at the finite retention limit below. The old unowned `captureTableTextOnlyClaim` is ignored. A result or failure's Text Only callback carries the nonce of its own run and can change only its owner's `accepted` record to `requested`. A late callback from a closed or superseded flow cannot request a different run. When a new image arrives while an older failure sheet is shown, the old flow closes before the new nonce is installed, so its synchronous idle render cannot clear the new claim.

Darwin notifications have no payload, and their observer API requires a concrete name. The helper therefore registers `io.github.anzchy.mado.capture.tableTextOnly.<nonce>` before sending each image request and unregisters it when that held image leaves. On that signal it reads and removes only a valid `requested` record for the named nonce, then releases only the matching held image to on-device OCR. A duplicate, missing, malformed or legacy record yields no image. The helper may retain the accepted images of both live Mado runs plus the newest sent image while a busy receiver drops it; a later send releases an unaccepted older image. At most 16 images remain in helper memory: when a seventeenth is held, the oldest image and its claim expire and its observer is removed. A requested action therefore survives replacement while its exact PNG is held, but a stalled notification can expire at this limit; no different PNG is substituted. The records hold only random IDs and state, never image bytes or paths. A restarted Mado has a new owner UUID, so it cannot request an old instance's record even if a process ID is reused. A crash can leave an unrequested record and its helper-held image until that helper exits or retention expiry; a new Mado lifetime cannot request it. The App Group and entitlements do not change.

## Amendment 2026-12-26: the Recognise Text hand-off

Recognise Text from the Capture Bar can use Cloud Recognition (ADR-0019, amendment of the same date). Mado makes the request, so the region has to reach Mado and the text has to come back.

- **What is added.** A text request with the PNG of the selected region, and a reply with either the recognised text or a failure class. Both are bound to one request by its nonce. A reply for a cancelled, replaced or expired request is never shown or copied.
- **Retention.** The request follows the existing image rule: it stays only until Mado takes it, the helper withdraws it, or it is 60 seconds old. The reply stays only until the helper takes it, the helper withdraws the request, or the same age limit. Both sides empty what they read, and the helper sweeps leftovers when it launches. Recognised text is as private as the image: neither app writes it to a log or to defaults.
- **Withdrawal.** A request the user cancelled, or one that ran out of time, before Mado took it must not be uploaded afterwards.
- **No new entitlement.** The same group and container; the helper still has no network access.
