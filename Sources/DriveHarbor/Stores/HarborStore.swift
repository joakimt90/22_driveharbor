import AppKit
import Combine
import Foundation
import HarborCore
import Darwin

final class HarborStore: ObservableObject {
    let disks = DiskService()
    let isPreview = CommandLine.arguments.contains("--preview")
    @Published var state = HarborState()
    @Published var notice = "Enrol each drive before using its controls."
    @Published var busy = false
    @Published var diskOperation = false
    @Published var mountingDriveToken: UUID?
    @Published var ready = false
    @Published var confirmed = Set<UUID>()
    @Published var revocationNotices: [String: String] = [:]
    @Published var activeBlockerSheet: BlockerSheetState?
    @Published var rateMB = 10
    @Published var ejectAfterQueue = true
    private var stateFile: StateFile?
    private var lockFD: Int32 = -1
    private var observation: AnyCancellable?
    private var control: WorkControl?
    private var lease: SessionLease?
    private var pendingEject: Drive?
    private var queueRunning = false
    private var sessionDrives = Set<DriveIdentity>()
    private var lastTrustRecords: [String: HarborQueueReducer.DriveTrustRecord] = [:]
    var storageURL: URL?
    var drives: [Drive] { disks.drives }
    init() {
        if isPreview {
            let ssd = DriveIdentity(volumeUUID: "Preview-SSD", mediaUUID: "sample-1", model: "Portable SSD", size: 1_000_000_000_000)
            let hdd = DriveIdentity(volumeUUID: "Preview-HDD", mediaUUID: "sample-2", model: "Archive dock", size: 4_000_000_000_000)
            disks.drives = [
                Drive(id: "preview-ssd", token: UUID(), name: "Working SSD", identity: ssd, mount: "/Preview/SSD", writable: false, free: 680_000_000_000, capacity: 1_000_000_000_000, solidState: true, health: "Health unavailable via this connection"),
                Drive(id: "preview-hdd", token: UUID(), name: "Archive HDD", identity: hdd, mount: nil, writable: false, free: 1_600_000_000_000, capacity: 4_000_000_000_000, solidState: false, health: "Health unavailable via this connection")
            ]
            notice = "Preview — sample drives. All drive controls are disabled."
            return
        }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("DriveHarbor", isDirectory: true)
            let values = try support.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsLocalKey])
            guard values.volumeIsInternal == true, values.volumeIsLocal == true else { throw HarborError.unsafe("State must live on the internal local disk.") }
            stateFile = try StateFile(directory: directory); storageURL = directory
            lockFD = open(directory.appendingPathComponent("session.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
            guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw HarborError.unsafe("Another Drive Harbor instance is active. Controls disabled.") }
            state = try stateFile!.load(); try stateFile!.save(state)
            ready = true
        } catch { notice = error.localizedDescription }
        disks.enrolledUUIDs = Set(state.enrollments.map { $0.identity.volumeUUID })
        observation = disks.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        disks.onChange = { [weak self] in
            self?.handleDisksChanged()
        }
        disks.start()
    }
    deinit { if lockFD >= 0 { close(lockFD) } }
    func enrolled(_ drive: Drive) -> Bool { state.enrollments.contains { $0.identity == drive.identity } }
    func trusted(_ drive: Drive) -> Bool {
        ready && enrolled(drive) && confirmed.contains(drive.token) && SafetyPolicy.matching(drive.identity, in: drives.map(\.identity))
    }
    private func currentTrustRecords() -> [HarborQueueReducer.DriveTrustRecord] {
        drives.map { drive in
            HarborQueueReducer.DriveTrustRecord(
                id: drive.id,
                name: drive.name,
                token: drive.token,
                identity: drive.identity,
                trusted: trusted(drive)
            )
        }
    }
    func syncTrustRecords() {
        lastTrustRecords = currentTrustRecords().reduce(into: [:]) { $0[$1.id] = $1 }
    }
    func handleDisksChanged() {
        lease?.revoke()
        confirmed = confirmed.intersection(Set(drives.map(\.token)))
        let currentRecords = currentTrustRecords()
        let diff = HarborQueueReducer.diffTrustTransitions(previous: lastTrustRecords, current: currentRecords)
        let currentIDs = Set(currentRecords.map(\.id))
        revocationNotices = revocationNotices.filter { currentIDs.contains($0.key) }
        for (id, message) in diff.revocations {
            revocationNotices[id] = message
        }
        if let disappeared = diff.disappearedNotice, !diskOperation {
            notice = disappeared
        }
        lastTrustRecords = currentRecords.reduce(into: [:]) { $0[$1.id] = $1 }
    }
    func enrol(_ drive: Drive) {
        guard ready, !busy, !diskOperation, drive.identity.canEnroll,
              SafetyPolicy.matching(drive.identity, in: drives.map(\.identity)),
              !state.enrollments.contains(where: { $0.id == drive.identity.volumeUUID }) else {
            notice = "Missing, duplicate or changed identity. Enrolment refused."; return
        }
        state.enrollments.append(Enrollment(identity: drive.identity, name: drive.name))
        confirmed.insert(drive.token)
        disks.enrolledUUIDs.insert(drive.identity.volumeUUID)
        revocationNotices.removeValue(forKey: drive.id)
        persist()
        syncTrustRecords()
        notice = "Enrolled \(drive.name). Mount on request is enforced while this app is running."
    }
    func confirm(_ drive: Drive) {
        guard ready, !busy, !diskOperation, enrolled(drive), SafetyPolicy.matching(drive.identity, in: drives.map(\.identity)) else {
            notice = "Identity changed or is ambiguous. Controls remain disabled."; return
        }
        let alert = NSAlert()
        alert.messageText = "Review \(drive.name)"
        alert.informativeText = "Model: \(drive.identity.model)\nVolume UUID: \(drive.identity.volumeUUID)\nDevice: \(drive.id)\nConfirm this is the intended drive. No queued job resumes automatically."
        alert.addButton(withTitle: "Confirm drive"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            guard ready, !busy, !diskOperation, enrolled(drive),
                  drives.contains(where: { $0.id == drive.id && $0.token == drive.token && $0.identity == drive.identity }),
                  SafetyPolicy.matching(drive.identity, in: drives.map(\.identity)) else {
                notice = "Drive state changed while reviewing. Confirm it again to mount or eject."; return
            }
            confirmed.insert(drive.token)
            revocationNotices.removeValue(forKey: drive.id)
            syncTrustRecords()
            notice = "Drive confirmed for this connection."
        }
    }
    private func persist() {
        do { try stateFile?.save(state) }
        catch { ready = false; control?.pause(); lease?.revoke(); notice = "State save failed. Writes disabled: " + error.localizedDescription }
    }
    private func queueSnapshot(hasJobsNeedingReview: Bool = false) -> HarborQueueReducer.Snapshot {
        HarborQueueReducer.Snapshot(busy: busy, diskOperation: diskOperation, queueRunning: queueRunning,
                                    ready: ready, hasJobsNeedingReview: hasJobsNeedingReview)
    }
    func mount(_ drive: Drive) {
        switch HarborQueueReducer.mountGate(queueSnapshot(), trusted: trusted(drive)) {
        case .open:
            break
        case .blocked(let reason):
            if !reason.isEmpty { notice = reason }
            return
        }
        diskOperation = true
        mountingDriveToken = drive.token
        disks.mount(drive) { result in
            self.diskOperation = false
            self.mountingDriveToken = nil
            self.notice = result.failureMessage ?? "Mount request accepted by macOS."
        }
    }
    func eject(_ drive: Drive) {
        switch HarborQueueReducer.ejectGate(queueSnapshot(), trusted: trusted(drive)) {
        case .open:
            break
        case .blocked(let reason):
            if !reason.isEmpty { notice = reason }
            return
        }
        queueRunning = false
        if HarborQueueReducer.ejectDispatch(busy: busy) == .parkDuringQueue {
            pendingEject = drive; control?.pause()
            notice = "Pausing at a safe checkpoint before ejecting…"
        } else { performEject(drive) }
    }
    private func performEject(_ drive: Drive) {
        guard let current = drives.first(where: { $0.token == drive.token && $0.identity == drive.identity }), trusted(current) else {
            notice = "Drive changed before eject. Review required."; return
        }
        diskOperation = true; notice = "Asking macOS to eject safely…"
        disks.eject(current) { result in
            self.diskOperation = false
            self.notice = result.failureMessage ?? "macOS confirmed safe ejection. You can switch the dock off manually."
        }
    }
    func addFolder(destination: Drive) {
        guard trusted(destination), destination.mount != nil, destination.writable, !busy, !diskOperation else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.message = "Choose a source folder on another enrolled external volume."
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        let path = selected.standardizedFileURL.path
        let sources = drives.filter { drive in
            guard let root = drive.mount else { return false }
            return path == root || path.hasPrefix(root + "/")
        }
        guard sources.count == 1, let source = sources.first, trusted(source), let root = source.mount else {
            notice = "Choose a folder on one confirmed external volume."; return
        }
        do { try SafetyPolicy.validatePair(source.identity, destination.identity) }
        catch { notice = error.localizedDescription; return }
        let relative = path == root ? "" : String(path.dropFirst(root.count + 1))
        state.jobs.append(CopyJob(source: source.identity, destination: destination.identity,
                                  sourceRelative: relative, title: selected.lastPathComponent))
        persist(); notice = "Added folder. Start queue when ready; source files remain untouched."
    }
    func reviewJob(_ id: UUID) {
        guard !busy, !diskOperation, let index = state.jobs.firstIndex(where: { $0.id == id }), state.jobs[index].needsReview else { return }
        let job = state.jobs[index]
        guard let source = drives.first(where: { $0.identity == job.source }), trusted(source), source.mount != nil,
              let destination = drives.first(where: { $0.identity == job.destination }), trusted(destination), destination.mount != nil else {
            notice = "Confirm and mount both original drives before reviewing the job."; return
        }
        let alert = NSAlert(); alert.messageText = "Resume \(job.title)?"
        alert.informativeText = "Source: \(source.name)/\(job.sourceRelative)\nDestination: \(destination.name)/\(job.outputName)\nAll existing completed files are reverified. A changed source or output stops the job. Retained partial files are not deleted."
        alert.addButton(withTitle: "Approve resume"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            state.jobs[index].state = .queued; state.jobs[index].message = "Resume approved; awaiting Start queue."
            persist()
        }
    }
    func startQueue() {
        switch HarborQueueReducer.startQueueGate(queueSnapshot(hasJobsNeedingReview: state.jobs.contains(where: { $0.needsReview }))) {
        case .open:
            queueRunning = true; sessionDrives.removeAll(); runNext()
        case .blocked(let reason) where !reason.isEmpty:
            notice = reason
        case .blocked:
            break
        }
    }
    func pause() { queueRunning = false; control?.pause(); notice = "Pausing; a partial file may be retained." }
    private func runNext() {
        guard queueRunning, ready, !busy, !diskOperation else { return }
        guard let index = state.jobs.firstIndex(where: { $0.state == .queued }) else {
            queueRunning = false; notice = "Queue verified."
            if ejectAfterQueue { ejectSessionDrives() }
            else { for drive in drives where sessionDrives.contains(drive.identity) { disks.refresh(drive) } }
            return
        }
        let job = state.jobs[index]
        guard let source = drives.first(where: { $0.identity == job.source }), trusted(source), let sourcePath = source.mount,
              let destination = drives.first(where: { $0.identity == job.destination }), trusted(destination), let targetPath = destination.mount,
              destination.writable, let journalDirectory = storageURL else {
            queueRunning = false; notice = "Confirm and mount both enrolled drives before starting."; return
        }
        let work = WorkControl(); let sessionLease = SessionLease()
        control = work; lease = sessionLease; busy = true
        state.jobs[index].state = .copying; state.jobs[index].message = "Preparing manifest…"; persist()
        guard ready else { busy = false; return }
        sessionDrives.formUnion([source.identity, destination.identity])
        let rate = rateMB * 1024 * 1024
        DispatchQueue.global(qos: .utility).async {
            let result: Result<Void, Error>
            do {
                try CopyEngine().run(job: job, sourceMount: sourcePath, destinationMount: targetPath,
                                     journalDirectory: journalDirectory, control: work, bytesPerSecond: rate,
                                     validate: { try sessionLease.check() }, progress: { update in
                    var saveError: Error?
                    DispatchQueue.main.sync {
                        guard let i = self.state.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                        self.state.jobs[i].state = update.phase
                        self.state.jobs[i].verified = update.verified; self.state.jobs[i].total = update.total
                        self.state.jobs[i].message = update.file
                        self.persist()
                        if !self.ready { saveError = HarborError.unsafe("State save failed.") }
                    }
                    if let saveError { throw saveError }
                })
                result = .success(())
            } catch { result = .failure(error) }
            DispatchQueue.main.async {
                self.busy = false; self.control = nil; self.lease = nil
                var jobSucceeded = false
                if case .success = result { jobSucceeded = true }
                if let i = self.state.jobs.firstIndex(where: { $0.id == job.id }) {
                    switch result {
                    case .success:
                        self.state.jobs[i].state = .complete; self.state.jobs[i].message = "SHA-256 verified • source preserved"
                    case .failure(let error):
                        self.state.jobs[i].state = (error as? HarborError).map { if case .paused = $0 { return .paused }; return .failed } ?? .failed
                        self.state.jobs[i].message = error.localizedDescription
                        self.notice = error.localizedDescription; self.queueRunning = false
                    }
                }
                self.persist()
                switch HarborQueueReducer.jobSettlement(succeeded: jobSucceeded, queueRunning: self.queueRunning, hasParkedEject: self.pendingEject != nil) {
                case .performParkedEject:
                    let drive = self.pendingEject; self.pendingEject = nil
                    if let drive { self.performEject(drive) }
                case .continueQueue:
                    self.runNext()
                case .settle:
                    break
                }
            }
        }
    }
    private func ejectSessionDrives() {
        let targets = drives.filter { sessionDrives.contains($0.identity) && trusted($0) }
        func next(_ remaining: ArraySlice<Drive>) {
            guard let drive = remaining.first else { return }
            diskOperation = true
            disks.eject(drive) { result in
                self.diskOperation = false
                if let error = result.failureMessage { self.notice = "Queue verified; auto-eject stopped: " + error }
                else { self.notice = "macOS confirmed safe ejection. Dock power remains manual."; next(remaining.dropFirst()) }
            }
        }
        next(targets[...])
    }
    func showBlockers(_ drive: Drive) {
        guard !busy, !diskOperation, drive.mount != nil else { return }
        activeBlockerSheet = BlockerSheetState(drive: drive)
        refreshBlockers(for: drive)
    }

    func refreshBlockers(for drive: Drive) {
        guard let mount = drive.mount else {
            activeBlockerSheet?.scanning = false
            activeBlockerSheet?.blockers = []
            activeBlockerSheet?.statusMessage = "Volume is no longer mounted."
            return
        }
        activeBlockerSheet?.scanning = true
        activeBlockerSheet?.statusMessage = "Checking visible open-file holders…"
        notice = "Checking visible open-file holders…"
        DispatchQueue.global(qos: .utility).async {
            let data = ReadOnlyProcess.run("/usr/sbin/lsof", ["-Fpcfan", "+f", "--", mount])
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let blockers = BlockerInspector.parseLsofOutput(text, mountPath: mount)
            DispatchQueue.main.async {
                guard self.activeBlockerSheet?.drive.id == drive.id else { return }
                self.activeBlockerSheet?.scanning = false
                self.activeBlockerSheet?.blockers = blockers
                if blockers.isEmpty {
                    self.activeBlockerSheet?.statusMessage = "No visible user holders found. Protected system processes may still be finishing."
                    self.notice = "Blocker check finished. No visible user holders found."
                } else {
                    let writers = blockers.filter { $0.access == .writing }.count
                    self.activeBlockerSheet?.statusMessage = writers > 0
                        ? "\(blockers.count) holder(s) found (\(writers) actively writing — close in app)."
                        : "\(blockers.count) visible holder(s) found. Quit non-writing user apps or close their files, then retry Safe eject."
                    self.notice = "Blocker check finished (\(blockers.count) visible holder(s))."
                }
            }
        }
    }

    func quitBlocker(_ blocker: VolumeBlocker, on drive: Drive) {
        guard blocker.canGracefullyQuit, !busy, !diskOperation else { return }
        guard let app = NSRunningApplication(processIdentifier: blocker.pid) else {
            activeBlockerSheet?.statusMessage = "\(blocker.command) (PID \(blocker.pid)) is not a GUI app or already exited. Close it manually and re-scan."
            return
        }
        let requested = app.terminate()
        if !requested {
            activeBlockerSheet?.statusMessage = "macOS did not accept graceful quit for \(blocker.command). Close its files manually."
            return
        }
        activeBlockerSheet?.scanning = true
        activeBlockerSheet?.statusMessage = "Asked \(blocker.command) to quit gracefully… re-scanning shortly."
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, let current = self.drives.first(where: { $0.id == drive.id && $0.token == drive.token }) else { return }
            self.refreshBlockers(for: current)
        }
    }

    func retryEjectFromBlockers(_ drive: Drive) {
        activeBlockerSheet = nil
        eject(drive)
    }
    func abandonJob(_ id: UUID) {
        guard !busy, !diskOperation else { return }
        let alert = NSAlert(); alert.messageText = "Remove job from queue?"
        alert.informativeText = "Source, destination output, partial files and checkpoint files will all be retained."
        alert.addButton(withTitle: "Remove job"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            state.jobs.removeAll { $0.id == id }; persist()
        }
    }
    func clearCompleted() {
        guard !busy, !diskOperation else { return }
        state.jobs.removeAll { $0.state == .complete }; persist()
    }
}

private extension Result where Success == Void, Failure == Error {
    var failureMessage: String? { if case .failure(let error) = self { return error.localizedDescription }; return nil }
}
