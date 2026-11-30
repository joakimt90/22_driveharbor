# Drive Harbor

Native macOS menu-bar utility for a small, local external-drive workstation. SwiftUI, Disk Arbitration, CryptoKit and POSIX file operations; no downloaded libraries, web server, network API, privileged helper or startup daemon.

Status: initial build candidate. The Intel MacBook Pro and its actual dock/drives must pass the checks in `docs/PRO-ACCEPTANCE.md` before archive use. No Pro installation or drive changes have been performed by this build task.

## Use

1. Open the app, then click the drive icon in the menu bar. The two small gauges show the first two attached volumes and their cached capacity use; all supported external volumes appear in the panel.
2. Check each drive's name, model and UUID before enrolling. Internal and network volumes are excluded. An incomplete or duplicate identity has no write controls.
3. After app launch or reconnect, use **Review drive**. Mount explicitly. Existing mounts are left alone; automatic mounts for enrolled volumes are vetoed only while Drive Harbor is running. The app does not alter fstab or guarantee that drives stay unmounted before login, while it is closed, or before it receives initial discovery events.
4. On the destination, choose **Copy here…**, then select a source folder on another enrolled external volume. Individual files can be copied by placing/selecting their containing folder. Both volumes must be confirmed and mounted.
5. Start the queue. Each job gets a new `Harbor-<job UUID>` output folder at the destination volume root. Source content and existing destination files are preserved. The original selected folder's contents go into that output folder.
6. Use **Pause**, or **Checkpoint & eject**. Visible partial files remain for review; resuming uses a new partial file and reverifies previously completed files. Start/resume is never automatic after launch, disconnect, errors or verification failure. Changed source content requires a new job; old output is retained.
7. Normal successful queue completion requests safe ejection of used drives by default. macOS may refuse. Switch the dock off manually only after macOS confirms safe ejection.

### Compare HDD cables

Open **Compare cables…**, confirm and mount one external drive, label the connected cable, and choose a regular file of at least 128 MB on that drive. **Run read test** reads the first 128 MB three times after requesting uncached reads from macOS; it never writes to the drive. Record the three observed rates and their median, the reported USB speed if macOS can associate it with the volume, and any failure. Safely eject before swapping cables, then review the same drive again and repeat with the same file and Mac port. Results stay in the panel for that session and clear when it closes. No queued copies or drive operations run during a test.

The read rate includes the HDD and enclosure, and USB speed may be unknown. A failed read or disconnect invalidates a run; it does not prove which component failed. Avoid using a cable that repeatedly disconnects for important transfers. This is a bounded comparison, not an electrical cable certification, drive health diagnosis, or sustained stress test.

**Safe eject never forces unmount, kills a holder or modifies another volume.** If another volume on the same physical disk is mounted, or physical mapping is uncertain, it refuses. Unmount sibling volumes in Finder first. The hand icon shows visible open-file holders once; that list may omit protected/system processes. Close files normally and retry. An unmounted volume still offers Safe eject if a previous physical eject failed.

## What safety means here

- One managed copy worker, utility priority, 512 KiB streaming buffer, 10 MB/s default or 30 MB/s selected rate. Reads and transfer writes are paced; metadata, sync and other apps are not CPU-capped or globally throttled.
- New output directories and exclusive file creation/publication. Source links, special files, nested mounts and unsafe relative paths are refused. Output directory identity is checked again on resume.
- File data is verified using SHA-256 after writing. File and directory metadata are copied with the platform's metadata-copy API, but metadata is not hash-verified. Hard links become independent copies; this is not a filesystem clone or Time Machine replacement.
- File sync, directory sync and an internal-disk manifest/checkpoint log. Power-loss durability ultimately depends on macOS, the filesystem, the dock and drive firmware. Read-back verification does not predict future failure or certify the hardware.
- Maximum 20,000 entries and 128 directory levels per batch. No continuous directory scans, previews, SMART polling, sustained stress tests, repairs or cleanup. The optional cable comparison performs three bounded, read-only 128 MB samples on a file you choose.
- Capacity/SMART metadata is requested at discovery, mounting, manual refresh and completion when automatic ejection is disabled. SMART may be absent behind USB, and even a reported Verified status does not establish overall health. No green “healthy” claim is inferred from missing data.
- Enrolment is volume UUID plus available media/device identity, model and size; connection tokens require renewed review. A clone with an identical identity cannot be distinguished with absolute certainty by software. Do not attach identical clones simultaneously.
- This app coordinates its own jobs. Finder, SMB clients, Time Machine, torrent clients and other apps can wake or use disks. Their open files are blockers; their work is not paused or controlled.
- No backup, format, repair, deletion, auto-login or background login item is configured. Existing backups remain a separate responsibility.

## Structure

| Layer | Ownership |
|---|---|
| Concept | Copy-only preservation, explicit drive trust, normal ejection, review after interruption |
| System | HarborStore owns queue/transitions; DiskService owns discovery/mount approval/normal OS requests; CopyEngine owns managed writes |
| Tool | Apple frameworks and bounded one-shot diskutil/lsof metadata queries |
| Implementation | `Sources/HarborCore`, `Sources/DriveHarbor`, `Tests/HarborCoreTests`, `script` |

State schema 1 lives under the current user's local internal `Library/Application Support/DriveHarbor`. The exact path can be opened from the app. It holds `state.json`, a session lock, per-job manifests and append-only verification logs. Corrupt/unknown state disables writes; corrupt checkpoints refuse the affected job. Completed-history removal and job removal retain on-disk checkpoints/output. Never put this state directory on SMB or an external drive.

## Build and verify

Run from this project directory:

```sh
./script/test.sh
./script/build_and_run.sh --preview
```

`--preview` shows labelled sample drives and disables their controls. No state file or disk observation is started in that mode. Normal launch uses an accessory menu-bar app with no Dock icon. `--verify` launches the real app with no drives enrolled by default. `--package` builds a universal release app into `dist/DriveHarbor.app`; `--build-only` stages a debug app without launching. The run script refuses to replace a running app: pause and quit it first. This avoids terminating an active copy to rebuild.

Full Xcode or working Command Line Tools plus a macOS SDK are required to build. The scripts reuse the locally established Swift Testing framework/plugin paths for CLT. CLT 27's missing SwiftUI macro plugin is handled with the installed 26.5 SDK when available; no installed developer tools are modified. Only two compiler jobs run at once.

The app bundle is ad-hoc signed for local testing, without Developer ID signing/notarization. Do not disable Gatekeeper globally. Distribution trust and a real Sequoia/Intel launch remain separate checks.
