# Verification — 2026-10-21

Verdict: implementation complete as an initial local build candidate, with target-hardware acceptance outstanding. Do not treat it as a proven archive controller yet.

| Requirement | Evidence | Result |
|---|---|---|
| Copy-only/no overwrite | Core tests: original/preexisting files preserved; exclusive output root; destination collision refused | PASS |
| Data verification/recovery | Hash checks, corruption failure, interrupted queue, paused resume/reverification, corrupt state/log rejection | PASS |
| Identity/path safety | Duplicate/changed identities, source links, destination links, traversal, replaced output root, changed mount path, linked state directory | PASS |
| Metadata | File resource fork and permissions round trip; nested/empty directory copy | PASS for tested local APFS fixtures; other filesystems pending |
| Lightweight idle design | No recurring timers/scans; one worker; 512 KiB buffers; bounded manifests; append-only per-file checkpoints | Code reviewed |
| Native UI | Actual running SwiftUI preview captured as `preview.png`; accessibility tree confirms disabled sample-drive controls, drive cards, workload selection, queue and quit | PASS |
| Core suite | `script/test.sh`: 22 tests, 1 suite, zero failures | PASS |
| Native and Intel builds | `script/build_and_run.sh --package`: arm64 and x86_64 release builds; universal lipo output | PASS |
| Intel runtime smoke | Earlier candidate observed as X86-64 translated; final launch and explicit-app retry selected ARM64 despite requested x86_64 | FINAL CHECK UNVERIFIED; real Pro launch required |
| Bundle integrity | `codesign --verify --deep --strict`; both architecture slices present | PASS before ZIP; archive round trip recorded separately |
| Native idle observation | Air release, panel closed: RSS about 75–82 MiB after startup, CPU usually 0.0%, stable CPU time; raw `idle-measurement.json` | Observed on Air before final guard-only changes; not a Pro benchmark |
| Real OS mount approval/busy eject | Actual DiskService in disposable virtual-image harness | BLOCKED as described below |
| Sequoia 15.7.4/8 GB Intel Pro/dock | No remote connection or installation performed | UNVERIFIED; Pro local agent/user owns `PRO-ACCEPTANCE.md` |
| Signing/distribution | Ad-hoc local signature; no Developer ID/notarization | Local testing only |

## Blocked platform check

Command: `python3 script/platform_check.py` from this project. Initial result: `Timed out: discover fixture`. One materially different diagnostic attempt printed the fixture's actual Disk Arbitration description and observed-record list. It showed that this virtual image omits `DADeviceInternal`; the controller requires an explicit external-device declaration and correctly excludes it. The product filter was not relaxed to make this harness pass.

Evidence: `platform-check-log.txt`, `platform-check-diagnostic-log.txt`. Both fixture directories under `dist/HarborFixture-*` are labelled INVALID/FAILED in those logs and retained, detached, for agreed disposition. They contain only task-created images/test helpers. They are excluded from the deliverable. No further unchanged retries were made.

Verification ownership transfers explicitly to the Pro local agent/user for physical-drive detection, mount veto, busy refusal, sibling-volume handling, OS-confirmed physical ejection and target idle performance. Start with disposable data and use `PRO-ACCEPTANCE.md`. Core filesystem tests and compilation do not substitute for these checks.

## Tooling limits and warnings

- Initial default build hit CLT 27's missing SwiftUIMacros plugin; initial XCTest import was unavailable. Reused FrameCrop's established SDK selection / Swift Testing framework and macro-path approach. No product behavior was weakened.
- The native SwiftPM backend emits a deprecation notice. The standard backend on this installation also hit the incomplete current SDK; the working native backend and 26.5 SDK are selected locally.
- Swift Testing's local framework requires macOS 14 while the app deployment target is macOS 13. This warning concerns the local test runner, not an app dependency.
- Intel linking warns that the installed compatibility-packs archive contains only arm64 slices. Linking succeeds. An earlier candidate launched through Rosetta, but final architecture-selection smoke checks were inconclusive as documented below. Actual Sequoia compatibility requires the Pro launch check.
- The CUA preview quit action ended the app; its following state read relaunched a normal instance. That task-owned idle instance was identified by exact executable path and stopped. No unrelated process was stopped.

## Final review corrections

One bounded review pass tightened mount-veto scope to explicitly external volumes, rejected stale metadata results with changed identity, respected reported read-only volume state, protected the app state directory against symlinks, bounded manifest/checkpoint memory, and added a last checkpoint before root metadata changes. Mounting refreshes cached capacity once; a completed queue refreshes it if automatic ejection is disabled. Metadata that crossed a mount-state change is re-read before use. Affected core checks were rerun: all 22 passed. Retained partial files have visible names. No UI layout change followed the inspected preview.

No Pro settings, external archives, backup configuration, login item, network listener, filesystem repair or SMART stress test was changed or run.

## Blocked final architecture-selection smoke check

The final universal bundle contains x86_64 and arm64 slices. `open --arch x86_64 -n` launched a process reported by sample as ARM64. One materially different diagnostic attempt used `open -n --arch x86_64 -a` with the explicit absolute app bundle; sample again reported ARM64. Both task-owned processes were identified by exact executable path and stopped. No further retries or product behavior changes were made.

Evidence retained: `intel-smoke-INVALID-native.txt`, `intel-smoke-INVALID-native-explicit-app.txt`. These are invalid evidence for an Intel runtime pass. An earlier candidate was observed as X86-64 translated, but that does not establish the final candidate's target-runtime status. Native Intel launch verification belongs to the Pro local agent/user and is the first step of PRO-ACCEPTANCE.md. This is a blocked check, not a verified Intel failure.
