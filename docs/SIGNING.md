# Signing NoxiumVault for customers

The test builds on the Releases page aren't signed by Apple. A build for customers needs this once. It also turns
on Touch ID, which macOS only allows in a build made with an Apple profile.

1. **Register the app.** developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > + > App IDs > App.
   Bundle ID, explicit: `com.milansharma.noxium.mac`. Leave Push off. For iCloud, see below.
2. **Make the profile.** Profiles > + > Distribution > Developer ID, for that App ID and your existing Developer ID
   Application certificate. Download it.
3. **Add the secrets.** This repo > Settings > Secrets and variables > Actions. GitHub doesn't show saved values, so use the original files.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID certificate and its key, `.p12`, base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when exporting it |
| `NOTARY_KEY_P8` | The App Store Connect API key, `.p8`, base64 |
| `NOTARY_KEY_ID` | Its key ID |
| `NOTARY_ISSUER_ID` | Its issuer ID |
| `NOXIUM_MAC_PROFILE` | The profile from step 2, base64 |
| `UPDATE_PRIVATE_KEY` | The update key, below |

To make the update key, run `openssl rand -base64 32 | tee ~/Desktop/noxium-update-key.txt | pbcopy` and paste it as
the secret. **Move that file somewhere safe and keep it.** Without it, installed copies can't be updated. Use a new
key for NoxiumVault, not one from another app.

To copy a file as base64: `base64 -i FILE | pbcopy`

Then run Actions > Release > Run workflow, and download `NoxiumVault.dmg` from the finished run.

## iCloud

The Mac app has its own container and never uses the iPhone app's. Until the profile includes it, builds simply leave iCloud out.

1. Identifiers > + > **iCloud Containers**: `iCloud.com.milansharma.noxium.mac`.
2. Identifiers > App IDs > `com.milansharma.noxium.mac`: turn on **iCloud** (include CloudKit support), choose Edit and tick
   only that container. Leave Push off.
3. [CloudKit Console](https://icloud.developer.apple.com) > that container > **Development** > Schema > Import Schema: choose
   `Config/CloudKitSchema.ckdb`. Then **Deploy Schema Changes** to Production. Fields can never be changed after this.
4. Changing the App ID makes the old profile invalid. Make a new Developer ID profile and replace the `NOXIUM_MAC_PROFILE` secret.

The Release log then says `iCloud: true`.

## Check on another Mac

Use a Mac with Touch ID that has never had Xcode, a throwaway pattern, and **copies** of files.

- [ ] The DMG opens and the app starts without a security warning beyond "downloaded from the internet"
- [ ] Everything in `TESTING.md` still passes
- [ ] Turn on Touch ID in Settings, lock, and open with Touch ID
- [ ] Quit, reopen, and open with Touch ID again
- [ ] Add a fingerprint in System Settings: Touch ID no longer opens the vault, and the pattern still does

If something fails, note the exact message. Touch ID errors include Apple's number, which says what went wrong.

## Sending out an update

Run the Release workflow from `main` with a higher version and **publish** turned on. It makes a GitHub release with
`NoxiumVault.dmg` and `appcast.xml`, which every installed copy checks once a day. Leave publish off to try a signed build
first. This repo has to stay public for updates to reach people, unless the feed moves to a website.

- [ ] Install a published version, publish a higher one, choose NoxiumVault > Check for Updates: it installs and reopens
- [ ] The vault still opens, and Touch ID still works
