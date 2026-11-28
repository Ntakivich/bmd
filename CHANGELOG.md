# Changelog

All notable changes to bmd. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions: [Semantic Versioning](https://semver.org/) (0.x: anything may change).

## [Unreleased]

## [0.1.1] - 2026-11-28

### Changed

- WATCH: the heat chart is gone, since heat stays nominal nearly all the time on Apple silicon. A line under the charts says when the Mac got warm or hot, and RIGHT NOW still tells as it happens.

### Fixed

- IMPROVE: memory no longer scores 0 when macOS only warned of low free memory. That warning can last a whole session on a Mac that feels fine; critical shortage still brings the score down.
- DISK: leftovers of removed apps recognised from the latest Homebrew Cask data.

## [0.1.0] - 2026-11-28

First public pre-release.

- **DISK**: caches and developer leftovers, data of removed apps, unused apps, duplicates, large and old files. Everything goes to the Trash, never straight away. Full Disk Access is checked on several protected places (macOS 27 moved the one most apps look at) and partial access is told apart.
- **WATCH**: sessions from ten minutes to a day. The live view says in words what keeps the Mac busy right now (RIGHT NOW) and draws CPU, memory, GPU, network, battery and heat with every sample. Reports name heavy, odd or suspicious programs: background work, memory that only grows, restart loops, unsigned programs in odd places, background items that run hidden scripts or borrow a company's name, programs posing as parts of macOS, and parts of macOS hard at work (with what they are doing). Energy is folded away unless an app stood out; an empty list says what was checked.
- **IMPROVE**: one health score from the last scan and the last session, a to-do list, a settings checkup from Apple's guides, the hardest session of the week and how the Mac took it, and a monster with moods. While WATCH runs it shows what is happening right now.
- "Open bmd when I log in" follows what macOS says, and says when the item is switched off in System Settings.

Known limits: Apple silicon and macOS 14 or later only; not notarised, so the first launch needs a confirmation (see docs/INSTALL.md); tested on few Macs so far.

[Unreleased]: https://github.com/Ntakivich/bmd/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/Ntakivich/bmd/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/Ntakivich/bmd/releases/tag/v0.1.0
