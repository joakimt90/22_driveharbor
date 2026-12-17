# Pro acceptance — disposable data first

Not yet executed on the MacBook Pro. A successful Air build is not target-hardware verification.

## Install candidate

Transfer the app ZIP and this document to the Pro. Extract the app into a visible user-chosen local folder. Do not replace an existing installation blindly. The candidate is locally ad-hoc signed, not notarized; use macOS's per-app approval if required. Never disable Gatekeeper or grant broad disk access merely to bypass an unexplained failure. Open the app and record whether it launches on Sequoia 15.7.4 / Intel.

Keep archive drives disconnected for the initial launch. No helper, network listener or login item should appear. Observe Activity Monitor after one minute idle and record actual CPU, memory and energy usage. This target has 8 GB RAM: do not accept high sustained idle CPU or growing memory. No numeric target-performance claim is made before measurement.

## Test only with expendable volumes/data

1. Connect one expendable SSD/HDD or two disposable test volumes. Confirm internal and network disks have no write controls. Record UUID/model/size and any reported SMART limitation.
2. Enrol the test volumes. Quit/reopen: each drive requires review. Reconnect: a new connection requires review. An unknown/changed/duplicate identity must not inherit trust.
3. Enrolment does not unmount an already-mounted drive. After review, safely eject. Reconnect with the app running: enrolled volumes should remain unmounted until Mount is requested. Verify this on the actual Pro and dock; do not change fstab or startup settings to mask a failure.
4. Queue a small source folder with nested directories, empty directories, a normal file and a file with metadata/resource fork. Destination must be a different enrolled volume. Confirm a new Harbor UUID folder appears and existing files stay untouched. Compare data hashes independently; confirm metadata needed by your archive.
5. Use a larger disposable file; Pause part-way. Original stays unchanged; a partial may remain. Resume requires approval and reverifies completed files. No unrelated file is removed.
6. Interrupt a disposable job by quitting normally after pausing, or restarting only with no live writes. Reopen: interrupted jobs require review. Do not pull a live HDD cable as a test on valuable media.
7. Change a copied test output, then resume: fail, retain output, stop the queue. Change the source: require a new job. Corrupt checkpoint data only in a disposable user-state test environment; fail without further writes.
8. With the queue inactive, open a disposable file on the test volume in another app and request Safe eject. macOS must either refuse because it is busy or allow a legitimate clean eject; Drive Harbor must never force-unmount, send `SIGKILL`, or stop active writers or system/driver daemons. Use Show blockers to inspect visible open-file holders; user-initiated graceful quit (`NSRunningApplication.terminate()`) is permitted only for non-writing user apps, followed by normal Safe eject.
9. Test actual dock topology. If another volume on the same physical disk is mounted, the app refuses to eject it. After normal unmount and successful OS eject, it may be safe to switch dock power off manually. Do not infer a stopped spindle from the UI.
10. Complete a disposable queue with automatic eject enabled. Confirm success is reported only after the OS callback, and all interrupted/failed cases leave the queue stopped. Record any encryption, filesystem, permission or dock issues before archive enrolment.

Optional future work, outside this build: unattended login/startup behavior, encrypted-volume UX, deeper SMART adapters, measured performance presets, backup integration, signed/notarized distribution. No archive move/delete, auto-repair or system-wide throttling is authorized by this checklist.
