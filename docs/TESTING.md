# Test checklist

Use a throwaway pattern and **copies** of files. Keep your only copy of nothing in a test build.

## Install

- [ ] Download `NoxiumVault.dmg`, open it and drag NoxiumVault to Applications
- [ ] Open NoxiumVault. macOS says it can't check the app: choose Done
- [ ] System Settings > Privacy & Security > scroll down > Open Anyway. You only do this once

## First run

- [ ] Draw fewer than 6 bolts: it says to draw at least 6
- [ ] Draw a pattern, then a different one: it says they didn't match
- [ ] Draw the same pattern twice: you get 8 recovery words. Write them down
- [ ] Type a wrong word when asked: it's refused. The right words continue
- [ ] Choose a backup folder, ideally on another drive: the vault opens, empty
- [ ] The pattern also works by clicking bolts one at a time then Return, and with the arrow keys and Space

## Adding files

- [ ] Drop photos, a video, a PDF, a Word or Excel file and a text file on the window: each gets a tick
- [ ] Choose Keep originals: they're still where they were
- [ ] Add another file and choose Move to Trash: it's in the Trash, and Put Back works
- [ ] Do that with files from the Desktop, Documents, Downloads and an external drive
- [ ] Do that with a file in iCloud Drive: the sheet warns that it leaves your other devices too
- [ ] Add a whole folder with the + button
- [ ] Add a large video (over 1 GB): progress moves and the app stays usable

- [ ] Add a Live Photo's two files (in Photos: File > Export > Export Unmodified Original): they become one item
- [ ] Add a file with a Finder tag: the sheet says tags aren't kept

## Looking at files

- [ ] Double-click a photo, video, PDF, text and Word file: each opens
- [ ] A Word file shows a notice about a temporary copy the first time
- [ ] The left and right arrows move between items. Esc goes back
- [ ] Skip around in a long video
- [ ] Open a Live Photo and press Space or the Live button: it plays. Exporting gives back both files
- [ ] The details button shows the date, size and place

## Organising

- [ ] Search with ⌘K. Sort from the View menu
- [ ] Select with ⌘-click, ⇧-click, ⌘A and the arrow keys
- [ ] Make an album, move items into it, rename it and delete it: the items stay
- [ ] Add items to Favourites by right-clicking, with ⌘D and with the heart in the viewer: they show under Favourites
- [ ] Right-click an album and choose New Album Inside. Open and close the outer one with its arrow
- [ ] Move an album into another, then to the top level
- [ ] Delete an album that holds another: the inner album and all items stay
- [ ] Delete an item with ⌘⌫, find it in Recently Deleted and recover it
- [ ] Delete one for good: it asks first
- [ ] Export an item, and drag one out to Finder: both copies open normally

## Locking

- [ ] Lock with the button, ⌘L, and ⌃⌥L from another app
- [ ] Closing the window, closing the lid and locking the screen each lock it
- [ ] Leave it for 5 minutes: it locks. A playing video keeps it open
- [ ] A wrong pattern opens nothing. After several, there's a wait with a countdown
- [ ] The recovery words open the vault
- [ ] Quit and reopen: it's locked and everything is still there

## Right-click in Finder

- [ ] Right-click a file and choose Send to NoxiumVault (it may be under Services or Quick Actions)
- [ ] While locked: it says Sealed, the original stays, and the file is in your main vault after unlocking
- [ ] While open: it's added, and you're asked about moving the original to the Trash
- [ ] Do it with several files at once, with a folder, and with NoxiumVault not running

## Menu bar

- [ ] While locked, drop a file on the menu bar icon: it says Sealed. Your original stays
- [ ] Unlock: the file is there
- [ ] Copy some text or a picture and press ⌃⌥V while locked: it's there after unlocking
- [ ] Drop a file on the icon while the vault is open: it's added
- [ ] ⌃⌥Space brings NoxiumVault up from another app

## Decoy and emergency patterns

- [ ] Settings > Decoy vault: set a second pattern. It opens a separate, empty vault
- [ ] Put something in it. Neither vault shows the other's files
- [ ] Seal a file from the menu bar, then open the decoy: nothing hints that a file is waiting
- [ ] **Last, on throwaway vaults only:** set an emergency pattern, lock and draw it. You get an empty vault, and the
      other patterns no longer work
- [ ] After that, lock and seal a file from the menu bar: it's in the remaining vault when you open it

## Backup

- [ ] Add a file: a few seconds later the sidebar shows a new backup time
- [ ] Unplug the drive, add a file: the sidebar says the backup needs attention. Reconnect and choose Back up now
- [ ] On another Mac, or a new user account on this one: choose Open a backup, pick the folder and draw the pattern.
      Everything is there

## iCloud

Only in signed builds with iCloud. Use a **separate Apple Account** and a throwaway vault, on two Macs or two user accounts.

- [ ] It's off at first. Settings > Keep this vault in iCloud explains what is sent, then turns on
- [ ] Add photos and a video over 1 GB: the sidebar counts down to "iCloud is up to date"
- [ ] Lock during a large upload, wait, and unlock: it carried on
- [ ] On the second Mac choose iCloud on the first screen and draw the pattern: thumbnails come first, then the files
- [ ] Open a file that hasn't downloaded yet: it's fetched next and opens by itself
- [ ] Rename, favourite and move items on both Macs, one of them offline: both end up the same within about a minute
- [ ] Delete an item for good on one: on the other it's in Recently Deleted
- [ ] Change the pattern on one, then draw the new one on the other while it's locked: it opens
- [ ] Sign in to a different Apple Account: nothing is sent, and Settings says why
- [ ] Turn iCloud off, change something, turn it on again: both changes are kept
- [ ] Delete the iCloud copy on one Mac: the other keeps its files, says the copy was deleted, and doesn't send it again
- [ ] **Last:** set an emergency pattern with "Also delete those vaults from iCloud", lock and draw it: the iCloud copy goes too,
      and the old pattern opens nothing on this Mac

## Buying

- [ ] Settings > Licence > Buy opens the checkout in the browser, for NoxiumVault, with the launch code filled in
- [ ] After paying, the key comes by email. Paste it in Settings: it says Licensed, and the limits are gone
- [ ] Use it on a second Mac. On a third it says the key is already on 2 Macs
- [ ] Remove it from one Mac: it works on the third
- [ ] Refund it: within about a week the free limits return. Everything still opens and exports

## Settings and accessibility

- [ ] Change the pattern: the old one stops working
- [ ] Make new recovery words: the old ones stop working
- [ ] "Check this vault" says every file is intact
- [ ] Take a screenshot with Hide from screenshots on, then off
- [ ] Turn on Reduce Transparency and Reduce Motion in System Settings: text stays readable and nothing shakes
- [ ] With VoiceOver, draw a pattern and open an item

## Not in this build

Touch ID and automatic updates. The free limits apply: 150 photos and files, 10 videos, 1 decoy.
Finder tags aren't kept. A Live Photo sent while NoxiumVault is locked is added as a separate photo and video.
