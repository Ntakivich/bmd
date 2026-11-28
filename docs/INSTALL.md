# Installing bmd from a download

This build is not from the App Store and is not notarised by Apple, so macOS will not open it the first time without your say-so. That is expected. It takes a minute.

1. Open the disk image and drag **bmd** onto **Applications** (from the zip: unzip, then drag).
2. Double-click it. macOS says it cannot verify the app. Click **Done** (not Move to Trash).
3. Open **System Settings > Privacy & Security**, scroll down to the message about bmd, and click **Open Anyway**. Confirm with your password or Touch ID.
4. bmd opens. From now on it opens normally.

On macOS 14, steps 2 and 3 are shorter: right-click the app, choose **Open**, then **Open** again.

## Two switches, then no more questions

1. In bmd press **PICK DISK**, then **Grant Access**.
2. Press **OPEN SETTINGS** and switch on **bmd** under Full Disk Access. Not in the list? Press **+** there and pick bmd (**SHOW bmd** shows where it is). Then press **REOPEN bmd**. The step turns green once macOS really opens protected places to bmd.

From macOS 27.3, Apple says, the dialog can offer to allow single folders instead. bmd can work with that, but then macOS asks about the other places during a scan; for no questions choose Full Disk Access.

macOS does not let an installer do this for you. If bmd asks again after an update although the switch is on, remove bmd from the list with the minus button and add it again.

## Checking the download

The download page lists a SHA-256 checksum. To check that your file is the one that was published:

```sh
shasum -a 256 ~/Downloads/bmd-*
```

The line printed must match the checksum on the page.

## What bmd can and cannot touch

- It has no network access at all: macOS enforces this, the app cannot turn it on.
- It runs in the App Sandbox and can only read the folder you pick, and Full Disk Access if you switch it on.
- It never deletes anything. Items you choose go to the Trash.

## Removing it

Drag bmd from Applications to the Trash. Its own data lives in `~/Library/Containers/app.bmd.mac`; delete that folder too if you want no trace.
