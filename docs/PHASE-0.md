# Phase 0: prove the risky parts

**Passes when** a notarised DMG, downloaded from the web, makes a vault, keeps its key behind Touch ID and moves a
dropped file to the Trash, on a Mac that has never had Xcode. If any of the three fails, stop and rethink.

## Set up once

1. **Make this repo private.** GitHub > Settings > General > Danger Zone > Change visibility.
2. **Register the app.** developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > + > App IDs > App.
   Bundle ID, explicit: `com.milansharma.noxium.mac`. Leave iCloud and Push off.
3. **Make the profile.** Profiles > + > Distribution > Developer ID, for that App ID and your existing Developer ID
   Application certificate. Download it.
4. **Add the secrets.** This repo > Settings > Secrets and variables > Actions. The first five have the same values
   as in `xmas-mac`; GitHub doesn't show saved values, so use the original files.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID certificate and its key, `.p12`, base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when exporting it |
| `NOTARY_KEY_P8` | The App Store Connect API key, `.p8`, base64 |
| `NOTARY_KEY_ID` | Its key ID |
| `NOTARY_ISSUER_ID` | Its issuer ID |
| `NOXIUM_MAC_PROFILE` | The profile from step 3, base64 |

To copy a file as base64: `base64 -i FILE | pbcopy`

Then run Actions > Release > Run workflow, and download `Noxium.dmg` from the finished run.

## Check on another Mac

Use a Mac with Touch ID that has never had Xcode, a throwaway pattern, and **copies** of files.

- [ ] The DMG opens and the app starts without a security warning beyond "downloaded from the internet"
- [ ] Draw a pattern twice: the vault opens
- [ ] Drop a photo from the Desktop: it says 1 of 1 added and checked
- [ ] Choose Move to Trash: the original is in the Trash, and Put Back works
- [ ] Select the photo in the list: it shows
- [ ] Lock, then draw a wrong pattern: nothing opens. Draw the right one: the photo is there
- [ ] Turn on Touch ID, lock, and open with Touch ID
- [ ] Quit, reopen, and open with Touch ID again
- [ ] Repeat the drop with a file from Documents, Downloads and an external drive
- [ ] Add a fingerprint in System Settings: Touch ID no longer opens the vault, and the pattern still does
- [ ] Close the lid while the vault is open: it is locked afterwards

If something fails, note the exact message. Touch ID errors include Apple's number, which says what went wrong.

## Known limits of this build

- Plain window, no design. Its vaults live in their own folder and phase 1 ignores them.
- Dropped folders are refused. That is phase 2.
- Only a file's contents are kept, not Finder tags or other extended attributes. Decide in phase 2 whether to warn.
