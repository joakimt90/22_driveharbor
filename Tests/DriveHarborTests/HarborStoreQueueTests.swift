import Testing
import Foundation
import Combine
import DiskArbitration
import HarborCore
@testable import DriveHarbor

/// MJ-042: app-layer queue coverage. Every test drives a mock
/// DiskCommandExecuting and/or the MockDiskController — no test ever executes
/// a real `diskutil` command or touches a real volume.
///
/// State-name mapping vs the brief: this codebase's queue states are
/// DriveTransitionState (idle/unmounting/ejecting/safeToRemove/failed) —
/// "Mounting/Mounted" is the app-level mount cycle ending in a coordinator
/// reset to idle, and "EjectFailed(reason: .activeCopyLock(siblingPath))" is
/// DriveTransitionState.failed(DiskOperationError.activeCopyLock(siblingPath:)).
@Suite
final class HarborStoreQueueTests {
    // ── fixtures ─────────────────────────────────────────────────────────────
    func drive(id: String = "disk4", mount: String? = "/Volumes/A",
               physical: [String] = ["disk3"], metadataReady: Bool = true) -> Drive {
        var drive = Drive(id: id, token: UUID(), name: "A",
                          identity: DriveIdentity(volumeUUID: "vol-\(id)", mediaUUID: "media-\(id)",
                                                  model: "Fixture", size: 1000),
                          mount: mount, writable: true)
        drive.physical = physical
        drive.metadataReady = metadataReady
        return drive
    }

    func waitUntil(timeout: TimeInterval = 2, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    final class CallRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var unmounts: [String] = []
        private var ejects: [String] = []
        func recordUnmount(_ id: String) { lock.lock(); unmounts.append(id); lock.unlock() }
        func recordEject(_ id: String) { lock.lock(); ejects.append(id); lock.unlock() }
        var unmountCalls: [String] { lock.withLock { unmounts } }
        var ejectCalls: [String] { lock.withLock { ejects } }
    }

    /// Mock DiskCommandExecuting: records every call, never spawns a process.
    final class MockCopyLockProbe: DiskCommandExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private var locked: Set<String>
        private var probed: [String] = []
        var lockedPaths: Set<String> {
            get { lock.withLock { locked } }
            set { lock.withLock { locked = newValue } }
        }
        var probedPaths: [String] { lock.withLock { probed } }

        init(lockedPaths: Set<String> = []) { self.locked = lockedPaths }

        func hasActiveCopyLock(mountPath: String) -> Bool {
            lock.withLock { probed.append(mountPath) }
            return lockedPaths.contains(mountPath)
        }
        func listDisks() throws -> [DiskInfo] { [] }
        func unmount(diskIdentifier: String) throws -> Bool {
            Issue.record("MockCopyLockProbe.unmount must never be called by DiskService")
            return false
        }
        func eject(parentDiskIdentifier: String) throws -> Bool {
            Issue.record("MockCopyLockProbe.eject must never be called by DiskService")
            return false
        }
    }

    func makeService(_ configure: @escaping @Sendable (inout MockDiskController.State) -> Void = { _ in },
                     lockedPaths: Set<String> = [],
                     probe: MockCopyLockProbe? = nil) -> (DiskService, MockDiskController, CallRecorder, MockCopyLockProbe) {
        let recorder = CallRecorder()
        let controller = MockDiskController(configure: { state in
            state.unmountHandler = { id, _ in recorder.recordUnmount(id) }
            state.ejectHandler = { id in recorder.recordEject(id) }
            configure(&state)
        })
        let mockProbe = probe ?? MockCopyLockProbe(lockedPaths: lockedPaths)
        let service = DiskService(controller: controller, retryPolicy: .immediate, copyLockProbe: mockProbe)
        return (service, controller, recorder, mockProbe)
    }

    // ── sibling-volume active-copy veto ──────────────────────────────────────
    @Test func siblingVolumeWithActiveCopyLockIsRefused() async {
        let (service, _, recorder, probe) = makeService(lockedPaths: ["/Volumes/B"])
        let target = drive(id: "disk4", mount: "/Volumes/A", physical: ["disk3"])
        let sibling = drive(id: "disk5", mount: "/Volumes/B", physical: ["disk3"])
        service.drives = [target, sibling]

        await #expect(throws: (any Error).self) {
            try await service.eject(target)
        }
        let settled = await waitUntil {
            if case .failed? = service.transitionStates["disk4"] { return true }
            return false
        }
        #expect(settled, "the veto must land in a failed transition state")
        if case .failed(let error)? = service.transitionStates["disk4"] {
            #expect(error.localizedDescription.contains("Active copy in progress on /Volumes/B"))
        }
        #expect(recorder.unmountCalls.isEmpty, "a locked sibling must veto before any unmount")
        #expect(recorder.ejectCalls.isEmpty)
        #expect(probe.probedPaths.contains("/Volumes/A") && probe.probedPaths.contains("/Volumes/B"))
    }

    @Test func ownVolumeWithActiveCopyLockIsRefused() async {
        // The MJ-002 race: an external copy is writing to /Volumes/EHDD_BACKUP
        // while its volume (or parent disk) is asked to eject.
        let (service, _, recorder, _) = makeService(lockedPaths: ["/Volumes/EHDD_BACKUP"])
        let target = drive(id: "disk6s2", mount: "/Volumes/EHDD_BACKUP", physical: ["disk6"])
        service.drives = [target]

        await #expect(throws: (any Error).self) {
            try await service.eject(target)
        }
        if case .failed(let error)? = service.transitionStates["disk6s2"] {
            #expect(error.localizedDescription.contains("Active copy in progress on /Volumes/EHDD_BACKUP"))
        }
        #expect(recorder.unmountCalls.isEmpty && recorder.ejectCalls.isEmpty)
    }

    @Test func cleanMultiPartitionEjectIsApprovedWhenSiblingsAreIdle() async {
        let (service, _, recorder, probe) = makeService()
        let target = drive(id: "disk4", mount: "/Volumes/A", physical: ["disk3"])
        let idleSibling = drive(id: "disk5", mount: nil, physical: ["disk3"])
        service.drives = [target, idleSibling]

        try? await service.eject(target)
        let settled = await waitUntil {
            service.transitionStates["disk4"] == .safeToRemove
        }
        #expect(settled, "idle siblings and no locks must approve the eject")
        #expect(recorder.unmountCalls == ["disk4"])
        #expect(recorder.ejectCalls == ["disk3"])
        #expect(probe.probedPaths == ["/Volumes/A", "/Volumes/A"],
                "only the target's mount is probed (pre- and post-unmount revalidation); the unmounted sibling is never probed")
    }

    @Test func lockPredicateProbesSelfAndMountedSiblingsOnly() {
        let probe = MockCopyLockProbe(lockedPaths: ["/Volumes/B", "/Volumes/C"])
        let target = drive(id: "disk4", mount: "/Volumes/A", physical: ["disk3"])
        let lockedSibling = drive(id: "disk5", mount: "/Volumes/B", physical: ["disk3"])
        let stranger = drive(id: "disk9", mount: "/Volumes/C", physical: ["disk8"])
        let unmountedSibling = drive(id: "disk6", mount: nil, physical: ["disk3"])

        let refusal = DiskService.siblingCopyLockRefusal(
            for: target, mountedDrives: [target, lockedSibling, stranger, unmountedSibling], probe: probe)
        #expect(refusal == "/Volumes/B")
        #expect(probe.probedPaths == ["/Volumes/A", "/Volumes/B"],
                "self + same-parent siblings only; unmounted and unrelated volumes are skipped")

        let clean = DiskService.siblingCopyLockRefusal(for: target, mountedDrives: [target], probe: probe)
        #expect(clean == nil)
    }

    // ── queue progression ────────────────────────────────────────────────────
    @Test func normalProgressionEndsInSafeToRemove() async throws {
        let (service, _, _, _) = makeService()
        let target = drive(id: "disk4", mount: "/Volumes/A", physical: ["disk3"])
        service.drives = [target]

        let sinkLock = NSLock()
        var emissions: [[String: DriveTransitionState]] = []
        let cancellable = service.$transitionStates.sink { snapshot in
            sinkLock.withLock { emissions.append(snapshot) }
        }
        defer { cancellable.cancel() }

        try await service.mount(target)
        try await service.eject(target)
        let settled = await waitUntil { service.transitionStates["disk4"] == .safeToRemove }
        #expect(settled)

        let sequence = sinkLock.withLock { emissions }.compactMap { $0["disk4"] }
            .reduce([] as [DriveTransitionState]) { acc, state in
                (acc.last == state) ? acc : acc + [state]
            }
        #expect(sequence.first == .idle, "a mount cycle resets the drive to idle")
        #expect(sequence.contains(.unmounting(force: false)))
        #expect(sequence.contains(.ejecting))
        #expect(sequence.last == .safeToRemove)
    }

    @Test func ejectCommandFailureLandsInFailedState() async {
        let busy = DiskOperationError.busy(bsdName: "disk4", status: DAReturn(kDAReturnBusy), detail: "volume is busy")
        let (service, _, recorder, _) = makeService { state in
            state.ejectHandler = { _ in throw busy }
        }
        let target = drive(id: "disk4", mount: nil, physical: ["disk3"])
        service.drives = [target]

        do {
            try await service.eject(target)
            Issue.record("eject must fail when the command fails")
        } catch {
            #expect(error.localizedDescription.contains("busy"))
        }
        let settled = await waitUntil {
            if case .failed? = service.transitionStates["disk4"] { return true }
            return false
        }
        #expect(settled, "Ejecting → EjectFailed on command failure")
        #expect(recorder.unmountCalls.isEmpty, "an unmounted drive goes straight to eject")
    }

    @Test func duplicateEjectClickIsDebouncedWhileEjectIsInFlight() async throws {
        final class ContinuationBox: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: CheckedContinuation<Void, Error>?
            func store(_ c: CheckedContinuation<Void, Error>) { lock.withLock { stored = c } }
            func resume() { lock.withLock { stored }?.resume() }
        }
        let box = ContinuationBox()
        let (service, _, _, _) = makeService { state in
            state.unmountHandler = { _, _ in
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    box.store(c)
                }
            }
        }
        let target = drive(id: "disk4", mount: "/Volumes/A", physical: ["disk3"])
        service.drives = [target]

        let ejectTask = Task { try await service.eject(target) }
        let reached = await waitUntil { service.transitionStates["disk4"] == .unmounting(force: false) }
        #expect(reached, "first eject must reach the unmounting state")

        do {
            _ = try await service.eject(target)
            Issue.record("the duplicate click must be refused while an eject is active")
        } catch let error as DiskOperationError {
            guard case .transitionInProgress = error else {
                Issue.record("expected transitionInProgress, got \(error)")
                return
            }
        }

        box.resume()
        do {
            _ = try await ejectTask.value
        } catch {
            Issue.record("the first eject should still complete after the debounce: \(error)")
        }
        let settled = await waitUntil { service.transitionStates["disk4"] == .safeToRemove }
        #expect(settled)
    }

    // ── HarborQueueReducer (pure store decisions) ────────────────────────────
    private func snapshot(busy: Bool = false, diskOperation: Bool = false,
                          queueRunning: Bool = false, ready: Bool = true,
                          hasJobsNeedingReview: Bool = false) -> HarborQueueReducer.Snapshot {
        HarborQueueReducer.Snapshot(busy: busy, diskOperation: diskOperation, queueRunning: queueRunning,
                                    ready: ready, hasJobsNeedingReview: hasJobsNeedingReview)
    }

    @Test func mountGateOpensOnlyForTrustedIdleStore() {
        #expect(HarborQueueReducer.mountGate(snapshot(), trusted: true) == .open)
        #expect(HarborQueueReducer.mountGate(snapshot(), trusted: false)
                == .blocked(reason: "Confirm this drive first — every new connection needs a review."))
        #expect(HarborQueueReducer.mountGate(snapshot(busy: true), trusted: true)
                == .blocked(reason: "Waiting for the current copy to reach a checkpoint."))
        #expect(HarborQueueReducer.mountGate(snapshot(diskOperation: true), trusted: true)
                == .blocked(reason: "Another drive mount or eject is already in progress."))
    }

    @Test func ejectGateDebouncesActiveOperationsButAllowsQueuePause() {
        #expect(HarborQueueReducer.ejectGate(snapshot(), trusted: true) == .open)
        #expect(HarborQueueReducer.ejectGate(snapshot(), trusted: false)
                == .blocked(reason: "Ejection stays locked until you confirm this drive for this connection."))
        #expect(HarborQueueReducer.ejectGate(snapshot(diskOperation: true), trusted: true)
                == .blocked(reason: "Another drive mount or eject is already in progress."),
                "an in-flight eject keeps diskOperation set — the duplicate click is refused")
        #expect(HarborQueueReducer.ejectGate(snapshot(busy: true), trusted: true) == .open,
                "a running copy is allowed through the gate; it parks via ejectDispatch")
    }

    @Test func diffTrustTransitionsProducesNoFalseAlarmWhenTrustPersists() {
        let token = UUID()
        let identity = DriveIdentity(volumeUUID: "vol-1", mediaUUID: "med-1", model: "Portable SSD", size: 1000)
        let prev = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: token, identity: identity, trusted: true)
        let curr = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: token, identity: identity, trusted: true)
        let diff = HarborQueueReducer.diffTrustTransitions(previous: ["disk4": prev], current: [curr])
        #expect(diff.revocations.isEmpty)
        #expect(diff.kinds.isEmpty)
        #expect(diff.disappearedNotice == nil)
    }

    @Test func diffTrustTransitionsDetectsReconnectRevocation() {
        let identity = DriveIdentity(volumeUUID: "vol-1", mediaUUID: "med-1", model: "Portable SSD", size: 1000)
        let prev = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: UUID(), identity: identity, trusted: true)
        let curr = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: UUID(), identity: identity, trusted: false)
        let diff = HarborQueueReducer.diffTrustTransitions(previous: ["disk4": prev], current: [curr])
        #expect(diff.kinds["disk4"] == .reconnected)
        #expect(diff.revocations["disk4"] == "Vault SSD needs a fresh confirmation. You confirmed this drive on a previous connection. Confirm it again to mount or eject. No copies or checkpoints changed.")
        #expect(diff.disappearedNotice == nil)
    }

    @Test func diffTrustTransitionsDetectsIdentityChangeRevocation() {
        let oldIdentity = DriveIdentity(volumeUUID: "vol-1", mediaUUID: "med-1", model: "Portable SSD", size: 1000)
        let newIdentity = DriveIdentity(volumeUUID: "vol-1", mediaUUID: "med-2", model: "Replacement SSD", size: 1000)
        let token = UUID()
        let prev = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: token, identity: oldIdentity, trusted: true)
        let curr = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Vault SSD", token: token, identity: newIdentity, trusted: false)
        let diff = HarborQueueReducer.diffTrustTransitions(previous: ["disk4": prev], current: [curr])
        #expect(diff.kinds["disk4"] == .identityChanged)
        #expect(diff.revocations["disk4"] == "Vault SSD’s identity changed since you confirmed it. Mount and eject stay locked until you review it. Nothing was written or deleted.")
        #expect(diff.disappearedNotice == nil)
    }

    @Test func diffTrustTransitionsEmitsDeterministicDisappearedNotice() {
        let identity = DriveIdentity(volumeUUID: "vol-1", mediaUUID: "med-1", model: "Portable SSD", size: 1000)
        let prevB = HarborQueueReducer.DriveTrustRecord(id: "disk5", name: "Backup B", token: UUID(), identity: identity, trusted: true)
        let prevA = HarborQueueReducer.DriveTrustRecord(id: "disk4", name: "Archive A", token: UUID(), identity: identity, trusted: true)
        let diff = HarborQueueReducer.diffTrustTransitions(previous: ["disk5": prevB, "disk4": prevA], current: [])
        #expect(diff.disappearedNotice == "Archive A disconnected. Reconnecting needs a fresh confirmation.")
        #expect(diff.revocations.isEmpty)
    }

    @Test func ejectDispatchParksWhileQueueCopies() {
        #expect(HarborQueueReducer.ejectDispatch(busy: true) == .parkDuringQueue)
        #expect(HarborQueueReducer.ejectDispatch(busy: false) == .performNow)
    }

    @Test func startQueueGateBlocksReviewJobsAndUnreadyStore() {
        #expect(HarborQueueReducer.startQueueGate(snapshot()) == .open)
        #expect(HarborQueueReducer.startQueueGate(snapshot(hasJobsNeedingReview: true))
                == .blocked(reason: "Review interrupted or failed jobs before starting the queue."))
        #expect(HarborQueueReducer.startQueueGate(snapshot(busy: true)) != .open)
        #expect(HarborQueueReducer.startQueueGate(snapshot(diskOperation: true)) != .open)
        #expect(HarborQueueReducer.startQueueGate(snapshot(ready: false)) != .open)
    }

    @Test func jobSettlementParksThePendingEjectAboveEverything() {
        #expect(HarborQueueReducer.jobSettlement(succeeded: true, queueRunning: true, hasParkedEject: true) == .performParkedEject)
        #expect(HarborQueueReducer.jobSettlement(succeeded: false, queueRunning: true, hasParkedEject: true) == .performParkedEject,
                "the original store tail performs a parked eject even after a failed job")
        #expect(HarborQueueReducer.jobSettlement(succeeded: true, queueRunning: true, hasParkedEject: false) == .continueQueue)
        #expect(HarborQueueReducer.jobSettlement(succeeded: true, queueRunning: false, hasParkedEject: false) == .settle)
        #expect(HarborQueueReducer.jobSettlement(succeeded: false, queueRunning: true, hasParkedEject: false) == .settle,
                "a failed job stops the queue")
    }

    // ── LiveDiskCommandExecutor (hermetic: injected runner, temp files) ──────
    @Test func parsesDiskUtilListPlistIntoDiskInfos() throws {
        let plist: [String: Any] = ["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk2", "TotalSize": 4_000_000_000,
             "Partitions": [
                ["DeviceIdentifier": "disk2s1", "VolumeName": "EHDD_BACKUP",
                 "MountPoint": "/Volumes/EHDD_BACKUP", "Size": 3_999_000_000],
                ["DeviceIdentifier": "disk2s2", "VolumeName": "Scratch",
                 "MountPoint": "/Volumes/Scratch", "Size": 1_000_000],
             ]],
            ["DeviceIdentifier": "disk7", "VolumeName": "Solo", "MountPoint": "/Volumes/Solo"],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let infos = try LiveDiskCommandExecutor.parseDiskUtilList(data)
        #expect(infos.count == 4)
        #expect(infos[0].bsdName == "disk2" && infos[0].parentBSDName == nil && infos[0].sizeBytes == 4_000_000_000)
        #expect(infos[1].bsdName == "disk2s1" && infos[1].parentBSDName == "disk2")
        #expect(infos[1].mountPath == "/Volumes/EHDD_BACKUP" && infos[1].volumeName == "EHDD_BACKUP")
        #expect(infos[3].bsdName == "disk7" && infos[3].parentBSDName == nil)
    }

    @Test func parsingGarbageThrowsInsteadOfReturningPartialData() {
        #expect(throws: (any Error).self) {
            _ = try LiveDiskCommandExecutor.parseDiskUtilList(Data("not a plist".utf8))
        }
    }

    @Test func unmountAndEjectDispatchDiskutilArgumentsWithoutRunningProcesses() throws {
        final class RunnerBox: @unchecked Sendable {
            var path: String?
            var args: [String] = []
        }
        let box = RunnerBox()
        let executor = LiveDiskCommandExecutor(runProcess: { path, args in
            box.path = path
            box.args = args
            return Data()
        })
        #expect(try executor.unmount(diskIdentifier: "disk4s2") == true)
        #expect(box.path == "/usr/sbin/diskutil")
        #expect(box.args == ["unmount", "disk4s2"])

        #expect(try executor.eject(parentDiskIdentifier: "disk3") == true)
        #expect(box.args == ["eject", "disk3"])
    }

    @Test func executorRefusesInvalidIdentifiersAndFailedRuns() {
        final class RunnerBox: @unchecked Sendable { var called = false }
        let box = RunnerBox()
        let failing = LiveDiskCommandExecutor(runProcess: { _, _ in
            box.called = true
            return nil
        })
        #expect(throws: (any Error).self) { try failing.unmount(diskIdentifier: "not-a-disk") }
        #expect(box.called == false, "non-BSD identifiers are refused before any process runs")
        #expect(throws: (any Error).self) { try failing.eject(parentDiskIdentifier: "disk3") }
        #expect(box.called == true)
    }

    @Test func hasActiveCopyLockChecksTheMarkerFileOnTheVolume() throws {
        let executor = LiveDiskCommandExecutor(runProcess: { _, _ in nil })
        let mount = FileManager.default.temporaryDirectory
            .appendingPathComponent("harbor-mj042-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mount) }

        #expect(executor.hasActiveCopyLock(mountPath: mount.path) == false)
        try Data().write(to: URL(fileURLWithPath: HarborCopyLock.lockPath(forMount: mount.path)))
        #expect(executor.hasActiveCopyLock(mountPath: mount.path) == true)
        #expect(HarborCopyLock.lockPath(forMount: "/Volumes/EHDD_BACKUP") == "/Volumes/EHDD_BACKUP/.ehdd_copy.lock")
    }
}
