# Security policy

bmd can be given Full Disk Access and offers to move files to the Trash, so security reports are taken seriously.

## Reporting a vulnerability

Please do not open a public issue for a vulnerability.

1. Preferred: on this repository's **Security** tab, press **Report a vulnerability**. The report is visible only to you and the maintainer.
2. If that does not work for you: email **shhecsat@gmail.com** with "bmd security" in the subject.

Please include:

- the bmd version and the macOS version
- what happens, and what you expected
- steps to reproduce, or a small proof of concept
- what an attacker would gain

Leave out personal data. Scan results and screenshots can show your user name, file names and installed apps, so replace them before sending. Never send passwords, tokens or keys.

bmd is maintained by one person in their spare time. Reports are handled on a best-effort basis, with no guaranteed response time. Please allow a reasonable time for a fix before publishing details. There is no bug bounty.

## Supported versions

Only the latest release is supported. Fixes are made there and not backported.

## What bmd promises

A way to break one of these is a vulnerability:

- **No network.** The app runs in the App Sandbox without any network entitlement.
- **Nothing is deleted.** Items the user chose are moved to the Trash. There is no code path that removes a user's file directly.
- **Protected places stay protected.** System folders, keychains, SSH and GPG keys, mail, messages and cloud storage are never offered and never moved, even if a rule or a crafted file name asks for it (`PathGuard`).
- **System items are only shown.** Leftovers in `/Library` are pointed out, never moved.
- **Nobody borrows bmd's access.** The app is signed with the hardened runtime, so other programs cannot load their code into it to use its Full Disk Access or its folder grant.
- **What bmd learns stays on the Mac.** Scans, sessions and settings are stored in the app's own container.

Especially interesting: symlink, hard link or path tricks that make bmd trash something other than what it showed; bypasses of `PathGuard`; sandbox escapes; crashes or hangs caused by crafted files, property lists or app bundles; rules that mark a user's own work as safe to delete.

## What is not a vulnerability

- macOS warns on first launch because releases are not notarised by Apple. This is known and described in [docs/INSTALL.md](docs/INSTALL.md).
- Anything that needs an attacker who already runs code as the same user or as an administrator, unless bmd gives them more than they had.
- Builds made with `--no-sandbox`, which is a debugging option.
- A cleanup suggestion that is wrong but harmless. Please open a normal issue for it.

## Checking a download

Each release lists SHA-256 checksums. See [docs/INSTALL.md](docs/INSTALL.md) for how to compare them. Download bmd only from this repository's releases.
