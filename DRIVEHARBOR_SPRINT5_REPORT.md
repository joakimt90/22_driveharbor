# DRIVEHARBOR_SPRINT5_REPORT.md

MJ-027 — Universal Release & LaunchCodes Fleet Alignment
Date: 2026-11-06 · Branch: main @ `db82615` (uncommitted, per brief) · Authority: MJ-027 brief
Result: **SEAL COMPLETE — all ladder steps exit 0**

## Numerical stats

| Gate | Target | Actual | Exit |
|---|---|---|---|
| `./script/test.sh` (baseline + post-edit) | 44 tests / 2 suites | 31 SafetyTests + 13 MountPolicyTests, both runs | 0 |
| `file …/MacOS/DriveHarbor` | 2 archs | `Mach-O universal binary with 2 architectures: [x86_64] [arm64]` | 0 |
| `codesign --verify --deep --strict` | exit 0 | valid | 0 |
| LaunchCodes verifier | drive-harbor ✅ | `✅ drive-harbor — [PASS] Folder exists` | 0 |
| Estate `verify-all.cjs` | 12/12 | 12/12 PASS | 0 |
| Universal build time | — | 33.7s (arm64 + x86_64 release + lipo) | — |

## Diff summary (4 files, +17 / −2)

| File | Change |
|---|---|
| `script/build_and_run.sh` | `--install` now takes the same universal path as `--package`: arm64 + x86_64 release builds → `lipo -create` → sign → backup → atomic ditto to `/Applications/HOMEDEV/DriveHarbor.app` (2 condition changes only) |
| `Sources/DriveHarbor/Stores/HarborStore.swift` (+3) | `@Published var mountingDriveToken: UUID?` — set in `mount()`, cleared in completion callback |
| `Sources/DriveHarbor/Views/DriveCard.swift` (+8) | Card status now surfaces transition states: `Mounting…` / `Ejecting…` (unmounting+ejecting) / `Safe to remove` / `Eject failed` from the already-published per-drive `transitionStates` |
| `Sources/DriveHarbor/Views/HarborPanel.swift` (+4) | `MenuDriveLabel` (MenuBarExtra label) shows a `arrow.triangle.2.circlepath` glyph while `store.diskOperation` is active, with accessibility label |

Safety invariants untouched: MountPolicy, SafetyTests (31), 0700 state directory, ReadOnlyProcess, DiskArbitration policy gates — zero lines changed outside the four files above.

## Install artifacts

- Installed: `/Applications/HOMEDEV/DriveHarbor.app` v0.1.0, universal (x86_64 + arm64), ad-hoc signed
- Previous install backed up: `/Applications/HOMEDEV/.HOMEDEV_BACKUPS/DriveHarbor.previous.app` (by `--install` atomic path)
- LaunchCodes audit sidecar: `/tmp/launchcodes_audit.md` (via `--report` flag; repo stays clean)

## Menu-bar status work (brief clause)

DriveHarbor is a `MenuBarExtra` (.window style) app. Prior state: the menu-bar label reacted only to copy-queue `busy`; the per-drive `DriveTransitionState` values published by `DiskService` (`.unmounting`, `.ejecting`, `.safeToRemove`, `.failed`) were never surfaced in any view, and the mount path had no per-drive tracking. Now: menu-bar label shows a transition glyph during any mount/eject operation; each drive card shows the exact transition state. UI-layer only; no state machine or policy changes.

## Notes & watch items

1. **x86_64 linker warning**: CLT's `libswiftCompatibilityPacks.a` has no x86_64 slice; the linker ignored it. The x86_64 slice links and signs cleanly (compat packs are only needed for back-deployment features not used here), but first real Intel/Rosetta launch is unverified — no Intel host in this estate. Structural validity verified via `lipo`/`codesign`.
2. **`--build-system native` deprecation warning** from SwiftPM — pre-existing flag used by both `--package` and `--install`; untouched (scope).
3. **Git hygiene deviation**: brief forbids commits unless directed — working tree intentionally dirty (4 modified files) at `db82615`. Commit ready on request.
4. Transition-state display covers eject flows fully; mount shows `Mounting…` via the new token plumbing (DiskArbitration offers no mount transition callback here).

## Rollback

`rm -rf /Applications/HOMEDEV/DriveHarbor.app && mv /Applications/HOMEDEV/.HOMEDEV_BACKUPS/DriveHarbor.previous.app /Applications/HOMEDEV/DriveHarbor.app` restores the arm64-only install. Repo: `git checkout -- script Sources` on the four files.
