# bmd — Manual Test Script

Things that cannot be checked automatically because they need a person, the system folder picker, or the Trash. Run them on the sandboxed build:

```sh
scripts/build-app.sh
open build/bmd.app
```

Note every step whose result differs from "Expected" and open an issue for it.

## 1. Access

| Step | Expected |
|---|---|
| Launch for the first time, DISK tab | "TWO SWITCHES, THEN NO MORE QUESTIONS" with PICK DISK |
| PICK DISK, choose **Macintosh HD** | Step 1 turns OK |
| QUIET SCAN | No question from macOS; results appear with a banner and FULL SCAN |
| IMPROVE | SCAN says "just now, quiet"; a tip offers a full scan |
| Back in DISK: ACCESS | The setup screen, with < RESULTS leading back |
| FULL SCAN without Full Disk Access | The setup screen, with SCAN ANYWAY and OPEN SETTINGS |
| Switch on Full Disk Access, REOPEN bmd | Step 2 turns OK and says how many of the protected places macOS opens. Switched off again and reopened: 2 is back |
| SCAN | No question from macOS; note the scan time and the "locations skipped" number |
| Quit and relaunch | Goes straight to the setup screen with both steps OK |
| During a scan | Terminal lines scroll, the file counter rises, CANCEL works and returns to the earlier results if there are any |
| Check that these appear when they exist: caches under `~/Library/Caches`, `~/.npm`, Homebrew cache, Docker data, leftovers in `~/Library/Containers` | Present. If a whole area is missing, that location was not readable |
| ACCESS, CHANGE, choose only your home folder, SCAN | Same kinds of results, limited to the home folder |

## 2. Results and Trash

| Step | Expected |
|---|---|
| Look at the top 30 `SAFE` items | Every one is a cache, regenerable data, or a leftover of an app you really uninstalled. **Any exception is a bug worth reporting with the path.** |
| Click a row | Explanation, path, and SHOW IN FINDER; COPY COMMAND where a command exists |
| Untick everything, tick one small `SAFE` item, TRASH SELECTED | Confirmation lists exactly that item; after confirming it is in the Trash and gone from the list |
| Put it back from the Trash in Finder | Restores to the original place |
| Make a 1.1 GB file in Downloads (`mkfile 1100m ~/Downloads/bmd-test.bin`), scan, rename it and make another under the old name, then TRASH it in bmd | Refused: "It changed since the scan"; both files are still there. Delete them afterwards |
| Expand an item marked `LOOK` with no checkbox (Docker data, a large app) | No TRASH button, only SHOW IN FINDER / COPY COMMAND |
| Tab and Space/Return through the screen with the keyboard only | Every button and row is reachable and works |
| Turn on VoiceOver and move through the results | Rows read as title, size and label |

## 3. WATCH

| Step | Expected |
|---|---|
| WATCH tab, pick 10 MIN, START WATCH | Monster appears in the menu bar; the terminal adds a line about every 5 s |
| Close the window | App keeps running; the menu bar monster shuffles its feet |
| Click the monster | Shows elapsed time, the busiest app, Open bmd, Stop Watching |
| Wait for the 10 minutes to end with the window closed | Monster stays in the menu bar; its menu says the report is ready; Open Report shows it; the monster then disappears |
| Keep something busy for over a minute while the live view is open (a game, an export, `yes > /dev/null` in Terminal) | RIGHT NOW names it within a minute and a half, says what it is, and IMPROVE shows the same line with LIVE VIEW |
| Play a game or export a video while watching | CPU and GPU charts follow it in LAST 5 MIN with every sample; in the report the dim blocks reach the peak named in the corner |
| Read the report | Charts are filled; energy is one closed row unless an app stood out; apps are ones you recognise, each finding's evidence matches what you know happened |
| Compare the top app's CPU with Activity Monitor during a session | Same ballpark. Memory may read lower than Activity Monitor (resident memory) |
| Close the lid for a few minutes mid-session | Session length excludes the sleep; no absurd CPU spike afterwards |
| Switch bmd off under System Settings > General > Login Items, then tick "Open bmd when I log in" | It stays unticked, says "Switched off in System Settings" and opens Login Items; switched on there and back in bmd, it is ticked |
| Tick "Open bmd when I log in" | With an ad-hoc signed build this may fail with a message; with a properly signed build it should appear in System Settings > General > Login Items |
| Quit bmd while watching, relaunch | The interrupted session is listed under PAST SESSIONS and opens |

## 4. Settings that change behaviour

| Step | Expected |
|---|---|
| System Settings > Accessibility > Display > Reduce Motion on | Screen changes cut instantly; the terminal cursor stops blinking |
| Light menu bar and dark menu bar | The monster is visible in both |

## 5. Permissions, window and cost

- Build with a signing identity, switch on Full Disk Access, reopen: step 2 turns OK and a scan raises no dialog. Rebuild: it is still on.
- Close the window while watching, click the Dock icon: the window returns. Minimise it, click again: it returns.
- Start a ten-minute WATCH with IMPROVE open: it updates by itself after a minute, and again every minute.
- Press REFRESH on IMPROVE: the line under the speech bubble says what changed, or "nothing changed".
- With the live view open, and the pointer elsewhere, "bmd ITSELF" stays around 1-2% after the first minute. It is the average of the last minute; scrolling without a break raises it by a few percent.
- `bmd --windowtest <log> --live` with `BMD_SCROLL=60` logs the cost of scrolling. Compare `minstr/s` (millions of instructions a second), not percent: percent depends on which core the scheduler picked.
- Every OPEN SETTINGS button under IMPROVE > CHECKUP leads to the right pane.

