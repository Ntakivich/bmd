# Releasing bmd

1. On `main`, a clean working tree and green CI. Run `scripts/update-leftovers.py`, review the diff, then `scripts/test.sh`.
2. Set `CFBundleShortVersionString` and `CFBundleVersion` in `App/Support/Info.plist`.
3. CHANGELOG: give `[Unreleased]` (or the version's heading) the version and date, add a new empty `[Unreleased]`, update the links at the bottom.
4. If the interface changed: `build/bmd.app/Contents/MacOS/bmd --snapshot /tmp/shots` and copy the screens to `docs/images` (the website uses them too); refresh the extra screens in `site/assets/img` the same way (`setup.png` is `1-disk-access` cut to 1220 px high, `watch-hub.png` is `5-watch-hub` cut to 1010, `watch-report.png` is `8-watch-report`, `checkup.png` is `9c-improve-checkup`).
5. Go through the relevant parts of [MANUAL-TEST.md](MANUAL-TEST.md) on the sandboxed build.
6. Commit "bmd X.Y.Z", `git push origin main`, wait for CI.
7. `scripts/package.sh` (no options). It refuses to run without the signing identity. Check `codesign -d --entitlements - build/bmd.app`: the sandbox, no network.
8. `git tag -a vX.Y.Z -m "bmd X.Y.Z" && git push origin vX.Y.Z`. Push only `main` and the tag, never `--mirror` or `--all`.
9. Draft a GitHub release on the tag: upload the .dmg, the .zip and the .sha256; paste the CHANGELOG section, the checksums and a link to [INSTALL.md](INSTALL.md); mark 0.x as a pre-release. Publish (with immutable releases the files cannot change afterwards).
10. Publishing the release rebuilds the website (`.github/workflows/pages.yml`) with the new links and checksums. Check that the Website run is green and the download button on the site gets the new version.
11. Download the .dmg from the release, compare `shasum -a 256` with the published line, and install it the way INSTALL.md says.
