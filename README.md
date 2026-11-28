<p align="center"><img src="App/Resources/AppIcon-1024.png" width="128" alt="bmd icon: a pixel monster"></p>

# bmd

A small 8-bit Mac utility that finds what can go, watches what is busy, and tells you what to do about it. Offline, sandboxed, free and open source.

**Website, install guide and how-tos: [ntakivich.github.io/bmd](https://ntakivich.github.io/bmd/)**

| DISK | WATCH | IMPROVE |
|---|---|---|
| ![DISK: leftovers of removed apps](docs/images/disk.png) | ![WATCH: the live view](docs/images/watch.png) | ![IMPROVE: health and advice](docs/images/improve.png) |

- **DISK** finds caches, developer leftovers, what removed apps left behind, unused apps, duplicates and large old files. Each item says what it is and whether it is safe to delete.
- **WATCH** samples your Mac while you work. RIGHT NOW says in plain words what keeps it busy at this moment; charts show CPU, GPU, memory, network and battery, with a line when the Mac got warm; the report lists what was heavy or odd: background CPU, memory that only grows, programs that keep restarting, unsigned programs in unusual places, background items that run hidden scripts.
- **IMPROVE** turns the last scan and the last session into one health score, a to-do list and a settings checkup based on Apple's guides, and shows how the Mac took its hardest session of the week. The monster tells you how it feels.

## Download

Needs macOS 14 or later on Apple silicon. Get the disk image from [Releases](https://github.com/Ntakivich/bmd/releases) and follow [docs/INSTALL.md](docs/INSTALL.md) (or the [illustrated version](https://ntakivich.github.io/bmd/install/)): the app is not notarised by Apple, so the first launch takes one extra confirmation.

## What it can and cannot do to your Mac

- **No network.** The app has no network entitlement, so macOS blocks it from going online. No accounts, no telemetry.
- **Nothing is deleted.** Items you pick go to the Trash, and only after you confirm.
- **Protected places stay protected.** Keychains, SSH keys, mail, messages, cloud storage, Photos libraries and system folders are never offered.
- **It is not an antivirus.** WATCH points out programs worth a look. It cannot prove that something is safe or harmful.

bmd is an early release, tested on few Macs. Read the list before you trash anything, and keep backups. Found something wrong? [Open an issue](https://github.com/Ntakivich/bmd/issues). For security problems, see [SECURITY.md](SECURITY.md).

## Build it yourself

Needs the Swift 6 toolchain (Xcode or the Command Line Tools). There are no third-party packages.

```sh
scripts/test.sh                      # core unit tests
scripts/build-app.sh                 # build/bmd.app, sandboxed
open build/bmd.app
```

Without a certificate the build is ad hoc signed, and macOS forgets Full Disk Access with every rebuild. `scripts/make-signing-identity.sh` creates a certificate of your own, once, in `~/.config/bmd-signing`. With it, permissions survive rebuilds. Keep that folder private and backed up.

`scripts/package.sh` makes the disk image, the zip and their checksums.

## For developers

- [docs/MANUAL-TEST.md](docs/MANUAL-TEST.md): checks that need a person
- [CONTRIBUTING.md](CONTRIBUTING.md): issues, ground rules, licence

| Path | What |
|---|---|
| `Packages/BMDCore` | All logic, no UI: scanner, rules, classifier, leftover detection, sampler, store, reports, health |
| `Packages/BMDCore/Sources/BMDCore/Resources` | Rules and advice, as data |
| `App` | SwiftUI app: design system, the three sections, the menu bar item |
| `scripts` | Build, test, package, icon, data and website scripts |
| `site` | The website: plain HTML and CSS, published to GitHub Pages by `.github/workflows/pages.yml` |

Tools:

```sh
build/bmd.app/Contents/MacOS/bmd --snapshot /tmp/shots       # render every screen with sample data
scripts/build-app.sh --no-sandbox                            # for the next line
BMD_ROOT=$HOME build/bmd.app/Contents/MacOS/bmd --selftest   # end-to-end run, changes nothing
cd Packages/BMDCore
swift run -c release bmd-scan / --explain    # what DISK would say, as text
swift run -c release bmd-watch 120           # a two-minute WATCH session, as text
```

`BMD_OUT` builds somewhere other than `build/`. `BMD_DATA` keeps test data out of your own history.

**The website.** `site/` holds the pages; `scripts/build-site.sh` adds the shared header and footer and the newest release's version, links and checksums (via `gh`). To look at it locally:

```sh
SITE_URL=http://localhost:8000 scripts/build-site.sh && python3 -m http.server -d build/site 8000
```

**Adding a cleanup rule.** Add an entry to `disk-rules.json`. A test builds a fixture from each rule's own pattern, and catalog validation rejects rules that target protected locations.

**Recognising leftovers.** Data named by a bundle id needs no entry. For apps whose folders carry a display name, add the maker to `vendors` in `disk-rules.json`: its bundle id prefixes, its folder names, and `keepsUserData` if those folders can hold the user's own work. Names that must never be reported go in `leftoverIgnore`. The broad list of known paths, `leftovers.json`, is generated by `scripts/update-leftovers.py` from Homebrew Cask's data. Run it before a release.

## Licence

[MIT](LICENSE). The fonts (Press Start 2P, VT323) are under the SIL Open Font License, and `leftovers.json` derives from [Homebrew Cask](https://github.com/Homebrew/homebrew-cask) (BSD 2-Clause). Their licences are included beside them.
