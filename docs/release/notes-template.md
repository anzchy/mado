picsee {{VERSION}} (build {{BUILD}}) for macOS 14 or later.

Download `Picsee-{{VERSION}}.dmg`, open it and drag picsee into Applications. The DMG and the app are signed with Developer ID and notarised by Apple.

SHA-256 of the DMG:

```
{{SHA256}}  Picsee-{{VERSION}}.dmg
```

Check it with `shasum -a 256 Picsee-{{VERSION}}.dmg`.

## What is in this version

<!-- The owner fills this in before publishing the draft. -->

## Not yet

Entry points marked 「即将推出」 / "Coming Soon" in the app are planned for a later version.

## Privacy

Mado collects no data. Images stay on your Mac. The only exception is Cloud Recognition, which is off until you turn it on with your own service key and agree; it can then send a viewer image you asked to recognise or an area selected with Recognise Text in the Capture Bar to your chosen service. If you previously agreed only for viewer images, Mado asks once more before the first Capture upload. Declining keeps Captures on-device and can be changed in Settings. Local diagnostics stay on your Mac and never record images, recognised text, access keys or addresses with credentials. The sandbox is on; it reads only the folders you choose. Mado contacts GitHub to check for updates and sends no system information. On its second launch it asks whether to check for updates automatically; you can change this in Settings → 更新 / Updates.
