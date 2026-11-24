# DriveHarbor — Local Project Memory

## Architecture Invariants
- **DiskCommandExecuting Protocol Seam**: Disk operations are abstracted behind the `DiskCommandExecuting` protocol, enabling unit testing of command pipelines without triggering real hardware disk modifications or eject calls.
- **Sibling Copy-Lock Eject Veto (MJ-042)**: Live disk operations evaluate running transfers before allowing volume dismounts, preventing data corruption from accidental mid-transfer drive ejections.
- **Universal Multi-Architecture Deployments**: Build scripts (`script/build.sh`) compile universal fat binaries targeting both Apple Silicon (`arm64`) and Intel (`x86_64`) via `lipo` before ad-hoc code signing.

## Resolved Bug Patterns & Sprints
- **Universal Binary Codesign**: Re-signing must occur AFTER `lipo` combines architectures; pre-signing individual architectures caused architecture mismatch invalidations.
- **Bash 3.2 Compatibility**: Shell scripts must use standard POSIX / Bash 3.2 constructs to guarantee compatibility across macOS default shells without requiring Homebrew bash.

## Panel Hierarchy & Consistency Pass (MJ-055, 2026-11-10)
- **Panel Layout Restructuring**: Reorganized the menu bar popover with clear drive card hierarchy, tactile used-space capacity bar, distinct `HarborChip` status badges, and a simplified 2-option workload picker (Fast vs Thorough).
- **Centralized Design System (`HarborStyle.swift`)**: All visual styling, paddings, and colors are consolidated into `HarborStyle.swift`; strictly 0 occurrences of hardcoded `.teal` exist outside the canonical style definition.
- **Presentation Logic Extraction (`DrivePresentation.swift`)**: Decoupled presentation formatting into pure Swift models with 17 new unit tests, bringing total test coverage to 78/78 passing tests.
- **Deployment**: Universal Release v0.1.0 build 2 (`74a022b`) compiled, signed, and deployed to `/Applications/HOMEDEV/DriveHarbor.app`; verified with LaunchCodes strict 80/80 and estate ladder 15/15.

## Trust-Lifecycle Visibility P1 Trio (`MJ-123`, 2026-11-19)
- **Sticky Safety vs. Kinetic OS State (`DrivePresentation.swift`, `DriveCard.swift`)**: Separated header trust chips (`Unmanaged` · `Needs review` · `Confirmed` with per-connection `.help` and `.accessibilityHint`) from kinetic button labels (`Mounting…`/`Ejecting…`), removed the redundant `Enrolled` capsule, and paired failed ejections with a separate `Eject failed` danger chip.
- **Non-Empty Gate Reasons & Pure Revocation Diff (`HarborQueueReducer.swift`, `HarborStore.swift`)**: Populated non-empty `.blocked(reason:)` strings in `mountGate`/`ejectGate` surfaced to `store.notice` + inline untrusted caption, hid `Safe eject` when unmounted, added pure `diffTrustTransitions(previous:current:)` (`reconnected` vs `identityChanged` card-local revocation notices + disappearance notice), and re-verified drive token/identity post-modal inside `confirm(_:)`.
- **Verification & Deployment**: **84/84 tests pass** (`31` `SafetyTests` + `53` `DriveHarborTests`), `0` `Color.teal` literals outside `HarborStyle.swift`, universal Release `DriveHarbor.app` (`v0.1.0 B3 @ 5f1bfa5`) signed, verified, and installed to `/Applications/HOMEDEV/DriveHarbor.app`.
