# Signing Noxium for customers

The test builds on the Releases page aren't signed by Apple. A build for customers needs this once. It also turns
on Touch ID, which macOS only allows in a build made with an Apple profile.

1. **Register the app.** developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > + > App IDs > App.
   Bundle ID, explicit: `com.milansharma.noxium.mac`. Leave iCloud and Push off.
2. **Make the profile.** Profiles > + > Distribution > Developer ID, for that App ID and your existing Developer ID
   Application certificate. Download it.
3. **Add the secrets.** This repo > Settings > Secrets and variables > Actions. The first five have the same values
   as in `xmas-mac`; GitHub doesn't show saved values, so use the original files.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID certificate and its key, `.p12`, base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when exporting it |
| `NOTARY_KEY_P8` | The App Store Connect API key, `.p8`, base64 |
| `NOTARY_KEY_ID` | Its key ID |
| `NOTARY_ISSUER_ID` | Its issuer ID |
| `NOXIUM_MAC_PROFILE` | The profile from step 2, base64 |

To copy a file as base64: `base64 -i FILE | pbcopy`

Then run Actions > Release > Run workflow, and download `Noxium.dmg` from the finished run.

## Check on another Mac

Use a Mac with Touch ID that has never had Xcode, a throwaway pattern, and **copies** of files.

- [ ] The DMG opens and the app starts without a security warning beyond "downloaded from the internet"
- [ ] Everything in `TESTING.md` still passes
- [ ] Turn on Touch ID in Settings, lock, and open with Touch ID
- [ ] Quit, reopen, and open with Touch ID again
- [ ] Add a fingerprint in System Settings: Touch ID no longer opens the vault, and the pattern still does

If something fails, note the exact message. Touch ID errors include Apple's number, which says what went wrong.
