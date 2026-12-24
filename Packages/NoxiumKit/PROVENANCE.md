# Where this code came from

`VaultCrypto`, `VaultStore` and `VaultMedia` (and their tests) were copied on 22 December 2026 from
`Packages/DarkroomKit` in the private `darkroom` repo, branch `claude/noxium-2.0-build33`, commit
`fa68c94bb4a6005bbb4f651c12a9670f0c74cea5`.

Copied, not linked, so work on the Mac app can never change the iPhone app.

- **Never change the format.** Names such as `darkroom.vault-key.v1` are part of the encryption. Changing one makes existing vaults unreadable.
- **Left out:** `VaultSync` (iCloud), `DarkroomUI` (iPhone theme), `PhotosBridge.swift` and `CameraController.swift` (iPhone only).
- **Fixtures** under `Tests/VaultStoreTests/Fixtures` stand for vaults already on people's phones. Never regenerate them.
- **Changed for the Mac:** `FileStore` has an optional flat layout (one folder for every vault), and `VaultManager`
  deletes an erased vault's files one by one to suit it. The default is still the iPhone's layout and its tests still run.
  What is inside the files and the database is the same.
- **Also changed for the Mac:** `VaultSession.replaceRecord`, so an open vault can take a pattern or setting changed on another Mac.
- iCloud for the Mac is this repo's own code in `MacCore/Cloud`, with its own container and record types. It isn't `VaultSync`.
- Mac-only code goes in `MacCore`. If a copied file has to change, list it here with the reason and add a test.
- A security fix in either copy has to be made in both by hand.

To see how the two copies differ, with `darkroom` checked out beside this repo:

    for t in VaultCrypto VaultStore VaultMedia; do diff -r ../darkroom/Packages/DarkroomKit/Sources/$t Packages/NoxiumKit/Sources/$t; done
