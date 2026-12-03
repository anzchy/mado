---
name: apple-developer-setup
description: "Set up and maintain Mado's Apple Developer distribution credentials: agreements, Developer ID certificate, notarisation password, Sparkle key and the `release-signing` environment secrets the release workflow reads. Use for first-time release signing, renewals and rotations, credential checks, or signing and notarisation errors. Not for building or publishing a release (#222) or for sandbox and entitlement decisions (ADRs)."
when_to_use: "Renewing or replacing the certificate, rotating the notarisation password or Sparkle key, or Xcode or notarytool errors such as \"PLA Update available\", a missing Developer ID identity, or App Store Connect compliance screening."
---

# Apple Developer setup for Mado

Mado ships outside the Mac App Store as a notarised DMG on GitHub Releases. It updates through Sparkle 2 (ADR-015, spec #212). The release workflow, run on a GitHub Actions macOS runner, needs a few credentials, and only the human who owns the Apple Developer team can create them. This skill covers getting those credentials, storing them, checking them and renewing them. The wizard [scripts/setup-secrets-wizard.sh](scripts/setup-secrets-wizard.sh) performs the storage part.

The six secrets live in the `release-signing` environment, not as repository secrets (#910). The owner is its required reviewer, and it deploys only from `main` and `mado-v*` tags; the environment settings, the rotation steps and the owner checklist for moving existing values are in [docs/release/README.md#signing-secrets](../../../docs/release/README.md#signing-secrets).

Decisions this follows, from the user on 2026-10-28:
- 「公证 DMG，GitHub Releases」
- 「GitHub Actions 自动发布」
- 「推 tag → 生成草稿 Release，你点发布」
- 「Sparkle 自动更新」
- 「B，改成 app 专用密码」: notarise with an app-specific password, not an App Store Connect API key.

## What only the human can do

Each of these needs the owner's Apple ID with two-factor authentication. The agent explains them and waits; it never asks for passwords or keys in chat.
1. Accept the latest agreements on developer.apple.com: the Program License Agreement, and on App Store Connect any agreement under Business. While one is pending, Xcode reports "PLA Update available" and certificate creation fails.
2. Create the Developer ID Application certificate. Only the team's Account Holder can, or an Admin the Account Holder has granted access to cloud-managed Developer ID certificates.
3. Create the app-specific password on account.apple.com.
4. Create the `release-signing` environment (Settings → Environments) before the wizard runs, and approve each release run's deployment in the GitHub web UI.
5. Run the wizard in their own terminal. It is interactive, so `!` inside an agent session won't work.

## The workflow

1. **Agreements.** Sign in at https://developer.apple.com/account and accept any updated agreement shown in the banner. Then check App Store Connect → Business.
2. **Certificate.** In Xcode → Settings → Accounts → (team GRT84NAK4T) → Manage Certificates… → + → Developer ID Application. Check it:
   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application:.*(GRT84NAK4T)"
   security find-certificate -c "Developer ID Application: Yong Cheng" -p | openssl x509 -noout -subject -enddate
   ```
   If Xcode reuses an older certificate, it may expire soon. Note the `notAfter` date; see Renewal below.
3. **Wizard.** From the repository root, run:
   ```sh
   .agents/skills/apple-developer-setup/scripts/setup-secrets-wizard.sh
   ```
   It writes only to the `release-signing` environment, which must already exist. It has six stages:
   1. checks that the gh login can write the environment's secrets;
   2. waits for the certificate;
   3. has you export it as a .p12 from Keychain Access;
   4. takes the Apple ID and app-specific password and checks them with `xcrun notarytool history`;
   5. creates the Sparkle EdDSA key with the latest Sparkle `generate_keys`, or reuses the one already in the keychain;
   6. sets the team variable and securely deletes its temporary files.

   In a first-time run (without `--migrate`), stages 3–5 offer to keep secrets that already exist, so a re-run after an interruption only redoes what is missing.

   To move credentials that already exist (the #910 move from repository secrets), run it with `--migrate` instead. Migration mode never tells you to create a certificate, app-specific password or Sparkle key. It stops when the existing certificate is missing, and it checks the existing Sparkle key's public half against `SUPublicEDKey` in `App/Info.plist` before storing any secret, also when the environment already holds a Sparkle key; a missing or mismatched key stops it with nothing stored. Migration overwrites the Sparkle secret from the validated key; there is no keep choice, for that or any other secret, because a stored value can't be checked. The steps are in [docs/release/README.md](../../../docs/release/README.md) (Moving the six secrets).
4. **Check the result**, without reading any secret:
   ```sh
   gh secret list --env release-signing -R anzchy/mado   # all six
   gh secret list -R anzchy/mado                         # none of the six
   gh variable list -R anzchy/mado
   cat ~/.mado/release/sparkle-public-ed-key.txt   # public key, 44 base64 characters
   ```
   Expected environment secrets: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `SPARKLE_ED_PRIVATE_KEY`. Expected variable: `DEVELOPMENT_TEAM=GRT84NAK4T`. No `ASC_*` secrets.
5. **End-to-end proof** comes from CI, not from this machine. The first `v0.0.1-rc.N` tag run of the release workflow (#222) imports the .p12, signs, notarises and staples. Until then, record "credentials stored, end-to-end NOT VERIFIED". Don't sign a test file locally just to check: macOS asks the user to allow `codesign` to use the private key.

## The contract with the release workflow

The workflow (#222) reads exactly the secret and variable names above. Its signed release job declares `environment: release-signing`, so the secrets come from that environment after the owner approves the run; `scripts/agents/signing-environment.mjs` fails the Agent tooling lane if a job without that environment references one of them.
- It imports `DEVELOPER_ID_P12_BASE64` and its password into a temporary keychain protected by `KEYCHAIN_PASSWORD`.
- It signs with hardened runtime and no get-task-allow, then checks the signed app with `node scripts/release/check-entitlements.mjs <Mado.app> --configuration release`. This fails on any entitlement beyond ADR-015's five or a wrong `-spks`/`-spki` name.
- It notarises with `xcrun notarytool submit --apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$DEVELOPMENT_TEAM" --wait`, then staples and validates with spctl.
- It signs the appcast with `SPARKLE_ED_PRIVATE_KEY`.
- The app's Info.plist carries the public key as `SUPublicEDKey` (#220).

Renaming a secret means changing the wizard, this skill, the workflow and `SIGNING_SECRETS` in `scripts/agents/signing-environment.mjs` in one PR.

## Renewal and rotation

Every rotation writes the new value into the `release-signing` environment (the wizard, or `gh secret set <NAME> --env release-signing -R anzchy/mado`), never as a repository secret. Afterwards check that `gh secret list -R anzchy/mado` still lists none of the six.

- **Certificate:** a Developer ID Application certificate lasts up to five years. The current one expires 2027-02-01. Before then, create a new one (step 2), re-run the wizard and answer **n** at stage 3 to replace the stored .p12. Apps already notarised keep opening after expiry; new builds can't be signed with the old certificate.
- **App-specific password:** revoke it on account.apple.com if it leaks, then generate a new one and re-run stage 4 by answering **n** to "keep".
- **Sparkle key:** never rotate it casually. Installed copies only trust the public key they shipped with. A new key needs a release signed with the old key that carries the new public key first.

## Rules

- Secrets go only into the `release-signing` environment's secrets. Never into repository secrets, the repository, a `.env`, chat, a report, a PR body or an issue.
- An agent never approves a release deployment, never edits the environment or its secrets, and never calls the `pending_deployments` API. The approval is the owner's click.
- Don't change system or privacy settings and don't pre-grant anything. A dialog belongs to the user.
- A team-level problem (agreements, roles, compliance screening) is the user's call. Explain it and give options.

Troubleshooting for the errors seen so far: [references/troubleshooting.md](references/troubleshooting.md).
