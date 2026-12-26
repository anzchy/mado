---
status: proposed
date: 2026-12-26
---

# ADR-024: On-device Recognition retries a failed request in a bundled XPC service

The architecture says Mado runs as one process and builds no XPC service of its own; Sparkle's installer and downloader are the only exception (architecture §1.2, ADR-006). Issue [#1107](https://github.com/anzchy/mado/issues/1107) (P7-12; ledger rows EXT-01, EXT-04 and EXT-05) adds a second exception. This ADR records why, and what it costs. On-device Recognition stays the engine that ADR-019 names. Its label (「本机识别」) and every acceptance in the ledger stay unchanged.

Sources: #1107 (root cause, reproduction and the added acceptance in its last comment); the #1107 brief and its r1b and r1c amendments (delegator, 2026-12-26).

## Context

On macOS 27.0.1, once the system purges the text recognition model cache, `VNRecognizeTextRequest` throws `CRImageReaderError` 1 within milliseconds. It keeps throwing on every later call until the process ends. A new process recognises the same image normally. The macOS 26.4 test Mac does not show the failure.

These were tried in process and did not help: other languages, request revision 2, the CPU device, and the Swift Vision API. `.fast` recognition does not recognise Chinese, so it is no fallback.

## Decision

1. **The in-process path stays first and unchanged.** Only when it throws `.recognitionFailed` does Mado send the same image to the bundled service `MadoTextRecognitionService.xpc` (`io.github.anzchy.mado.text-recognition`). The service's result is returned as an ordinary on-device result. `.invalidImage`, `.cancelled` and an empty successful result are never retried.
2. **One service process, kept alive, never reused after a failure.**
   - The service serves requests one after another or at the same time, so a request in a row pays no launch.
   - After a `.recognitionFailed` inside the service, that process takes no more requests. It ends about 1 s after its last answer has gone. The client then makes one more attempt, in a new process.
   - When that second attempt also fails, the caller gets the original in-process error, so the current notice stays.
   - The service ends by itself after about 60 s without a request. A request that arrives while it is ending gets a new process, not an error.
   - One 30 s limit covers the whole retry. Cancelling one request does not disturb another.
3. **The service is sandboxed and holds no other entitlement**: no network, no files, no App Group. It is embedded in both Mado.app and MadoCaptureHelper.app, signed inside-out with hardened runtime, and carries the App's version keys. `check-package`, `check-entitlements` and the release build accept exactly it.
4. **The failure hook is for tests only.** The test image that makes the service fail exists only in Debug builds (`#if DEBUG` in the service's `main.swift`). The Release binary does not contain it.

## Considered options

- **Keep recognising in process and give up.** That is the behaviour #1107 reports: no text until Mado restarts.
- **Restart Mado or the helper for the user.** It loses the user's state, and it is visible.
- **A new process per request.** This was the first design. launchd launches a service at most once every 10 s or so, so two requests in a row would wait. The r1b amendment replaced it with the long-lived service above.
- **A command-line helper started with `Process`.** In the sandbox it would need its own signing and inheritance setup, and it brings no lifetime management. An XPC service gives launchd's lifetime, sandbox and code-signing checks for free.

## Consequences

- **Size.** Each Release copy of the service is about 6.9 MB. The two copies add about 13.4 MB, about +48 % on the Release Mado.app measured on 2026-12-26.
- **Time.** On the macOS 26.4 test Mac, with the Debug service: cold about 0.26 s, warm about 0.05 s. The attempt after a failure waits about 10 s for launchd's relaunch limit; the first launch of a new copy sometimes does too.
- **Sandbox container per signer.** The service's container (`~/Library/Containers/io.github.anzchy.mado.text-recognition`) remembers the signer that first ran it. On a Mac where a Development-signed copy ran first, a differently signed copy was refused at start. The client then stayed within its limits and reported the original error. Users of one signed release are not affected; test Macs are.
- **Logging.** Category `text-recognition` logs the in-process failure (domain, code) and the retry outcome. It never logs text, image data, size, path or file name.
- The macOS 27 device check is pending; the ledger rows say so.
