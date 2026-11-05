# DriveHarbor Sprint 4 Report — Promotion & Install

**Date:** 2026-11-05
**Repo:** `22_DRIVEHARBOR` (`main` @ `845c7d7`, clean — **no commits made**)
**Mode:** Atomic macOS App Promotion & Strict Verification
**Result:** ✅ All 5 ladder gates green; DriveHarbor 0.1.0 installed and registered

---

## 1. Summary

The bash 3.2 `set -u` unbound-variable crash in `script/test.sh` was fixed, `--install` was added to `script/build_and_run.sh` implementing the atomic HOMEDEV deployment pattern (backup → deploy → verify), and DriveHarbor.app was release-built, ad-hoc signed, and installed to `/Applications/HOMEDEV/DriveHarbor.app`. The LaunchCodes registry now points the `drive-harbor` entry at the installed bundle.

## 2. Verification Ladder

| Gate | Command | Result |
|---|---|---|
| 1. Unit tests | `./script/test.sh` | 44/44 pass (31 MountPolicy/coordinator + 13 MountPolicy suites), exit 0 |
| 2. Build + install | `./script/build_and_run.sh --install` | Release build 30.4s, signed, installed, exit 0 |
| 3. Bundle integrity | `codesign --verify --deep --strict /Applications/HOMEDEV/DriveHarbor.app` | Exit 0 |
| 4. Registry | `python3 04_PROJECTMONITOR/01_LAUNCHER/launchcodes_verifier.py --json …` | Exit 0, drive-harbor ✅ |
| 5. Estate checks | `node 00__WEEKLY_TASKS/verify-all.cjs` | LADDER PASSED 11/11, exit 0 |

Note on gate 4: the verifier requires `--json <path>` (the brief's invocation was abbreviated); it was run with the flag. `plutil -p` on the installed bundle confirms `CFBundleIdentifier: local.joakim.driveharbor`, `LSUIElement: true`, `CFBundleShortVersionString: 0.1.0`.

## 3. Files Changed

### `script/test.sh` (1 line)
- Line 13: `"${HARBOR_ARGS[@]}"` → `${HARBOR_ARGS[@]+"${HARBOR_ARGS[@]}"}` — bash 3.2 safe expansion of a possibly-empty array under `set -u` (fires when `xcode-select` points at Xcode rather than CLT, making `HARBOR_ARGS` empty).

### `script/build_and_run.sh` (+3 blocks, no existing logic altered)
- **Build section:** new `--install` branch — `swift build --build-system native -j 2 -c release` (single-arch host build per sprint spec; `--package` universal flow untouched).
- **Case statement:** new `--install` branch implementing the atomic pattern:
  1. `codesign --verify --deep --strict` on the staged `dist/DriveHarbor.app`
  2. `mkdir -p /Applications/HOMEDEV/.HOMEDEV_BACKUPS`
  3. Existing install (if any) moved to `…/.HOMEDEV_BACKUPS/DriveHarbor.previous.app` (prior contents of that backup replaced)
  4. `/usr/bin/ditto` staged → `/Applications/HOMEDEV/DriveHarbor.app`
  5. Destination re-verified: `codesign --verify --deep --strict` + `plutil -lint`
- **Usage string** updated to include `--install`.
- Bundle assembly (Info.plist heredoc, icns generation, ad-hoc `codesign --force --sign -`) reused unchanged — brief's required plist keys were already present.

### `04_PROJECTMONITOR/01_LAUNCHER/launchcodes.json` (1 field)
- `drive-harbor.floor`: `"22_DRIVEHARBOR"` → `"/Applications/HOMEDEV/DriveHarbor.app"`.
- Terminals already carried `"Launch app"` (first) + `"dev"` (second) exactly per spec — no terminal edits needed.

## 4. Install State

- **Installed:** `/Applications/HOMEDEV/DriveHarbor.app` (ad-hoc signed, LSUIElement menubar app)
- **Rollback:** `/Applications/HOMEDEV/.HOMEDEV_BACKUPS/DriveHarbor.previous.app` (pre-sprint copy found at install time — a same-day partial deploy — retained untouched)
- **App not launched** post-install; launch path is the LaunchCodes "Launch app" terminal (`open "/Applications/HOMEDEV/DriveHarbor.app"`)
- `Sources/`, `Tests/`, all 44 unit tests, and backup directory contents preserved

## 5. Risks / Notes

- `--install` builds **arm64-only** (host arch, per brief) unlike `--package` (universal). Intel Macs would need `--package` + manual promotion; flagged for awareness only — this machine is Apple Silicon.
- `swift build --build-system native` emits deprecation warnings (upstream SPM); pre-existing, cosmetic, no action taken.
- The brief's verifier command omitted the required `--json` flag; documented correct invocation above.
- No git commits made; all changes left uncommitted for owner review.
