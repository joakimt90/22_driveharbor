import Foundation
import Combine
import DiskArbitration
import HarborCore
import os

enum DriveTransitionState: Sendable, Equatable {
    case idle
    case unmounting(force: Bool)
    case ejecting
    case safeToRemove
    case failed(Error)

    static func == (lhs: DriveTransitionState, rhs: DriveTransitionState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle),
             (.ejecting, .ejecting),
             (.safeToRemove, .safeToRemove):
            return true
        case let (.unmounting(lForce), .unmounting(rForce)):
            return lForce == rForce
        case let (.failed(lErr), .failed(rErr)):
            let lNS = lErr as NSError
            let rNS = rErr as NSError
            return lNS.domain == rNS.domain && lNS.code == rNS.code && lErr.localizedDescription == rErr.localizedDescription
        default:
            return false
        }
    }
}

enum DiskOperationError: LocalizedError, Sendable, Equatable {
    case busy(bsdName: String, status: DAReturn, detail: String?)
    case dissented(bsdName: String, status: DAReturn, detail: String)
    case unavailable(bsdName: String)
    case transitionInProgress(bsdName: String)
    case policyRefused(String)
    case activeCopyLock(siblingPath: String)

    var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case let .busy(_, _, detail):
            return detail ?? "Drive is currently busy. Close open files and try again."
        case let .dissented(_, _, detail):
            return detail
        case .unavailable:
            return "Drive unavailable."
        case .transitionInProgress:
            return "A mount or eject operation is already in progress for this drive."
        case let .policyRefused(reason):
            return reason
        case let .activeCopyLock(siblingPath):
            return "Active copy in progress on \(siblingPath). Ejection refused until the copy finishes."
        }
    }

    func asHarborError() -> Error {
        HarborError.unsafe(errorDescription ?? "macOS refused the disk operation.")
    }
}

struct DiskRetryPolicy: Sendable {
    let maxAttempts: Int
    let baseDelayNanoseconds: UInt64
    let maxDelayNanoseconds: UInt64

    static let `default` = DiskRetryPolicy(
        maxAttempts: 4,
        baseDelayNanoseconds: 150_000_000,
        maxDelayNanoseconds: 1_200_000_000
    )

    static let immediate = DiskRetryPolicy(
        maxAttempts: 1,
        baseDelayNanoseconds: 0,
        maxDelayNanoseconds: 0
    )

    init(maxAttempts: Int, baseDelayNanoseconds: UInt64, maxDelayNanoseconds: UInt64) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelayNanoseconds = baseDelayNanoseconds
        self.maxDelayNanoseconds = maxDelayNanoseconds
    }

    func delayNanoseconds(forAttempt attempt: Int) -> UInt64 {
        guard attempt > 1, baseDelayNanoseconds > 0 else { return 0 }
        let shift = min(attempt - 2, 6)
        let scaled = baseDelayNanoseconds.multipliedReportingOverflow(by: UInt64(1 << shift))
        let clamped = scaled.overflow ? maxDelayNanoseconds : min(scaled.partialValue, maxDelayNanoseconds)
        let jitter = UInt64.random(in: 0...(clamped / 5 + 1))
        return min(clamped + jitter, maxDelayNanoseconds)
    }
}

protocol DiskArbitrationControlling: Sendable {
    var isAvailable: Bool { get }
    func start(
        onDiskUpsert: @escaping @Sendable (_ bsdName: String, _ description: [String: Any], _ wholeDescription: [String: Any]) -> Void,
        onDiskDisappeared: @escaping @Sendable (_ bsdName: String) -> Void,
        onMountApproval: @escaping @Sendable (_ bsdName: String, _ description: [String: Any]) -> String?
    )
    func stop()
    func mount(bsdName: String) async throws
    func unmount(bsdName: String, force: Bool) async throws
    func eject(wholeDiskBSDName: String) async throws
    func fetchDiskInfo(bsdName: String) async -> [String: Any]?
}

actor DriveTransitionCoordinator {
    private var states: [String: DriveTransitionState] = [:]
    private let retryPolicy: DiskRetryPolicy
    private let onStateChange: @Sendable (String, DriveTransitionState) -> Void

    init(
        retryPolicy: DiskRetryPolicy = .default,
        onStateChange: @escaping @Sendable (String, DriveTransitionState) -> Void
    ) {
        self.retryPolicy = retryPolicy
        self.onStateChange = onStateChange
    }

    func state(for bsdName: String) -> DriveTransitionState {
        states[bsdName] ?? .idle
    }

    func reset(bsdName: String) {
        setState(.idle, for: bsdName)
    }

    func executeEject(
        drive: Drive,
        forceUnmount: Bool,
        controller: DiskArbitrationControlling,
        revalidatePolicy: @escaping @Sendable () async -> Error?
    ) async throws {
        let current = state(for: drive.id)
        switch current {
        case .unmounting, .ejecting:
            throw DiskOperationError.transitionInProgress(bsdName: drive.id)
        case .idle, .safeToRemove, .failed:
            break
        }

        guard drive.physical.count == 1 else {
            let err = DiskOperationError.policyRefused("Physical drive mapping is uncertain. Ejection refused.")
            setState(.failed(err.asHarborError()), for: drive.id)
            throw err.asHarborError()
        }
        let wholeBSD = drive.physical[0]

        if let refusal = await revalidatePolicy() {
            let err = (refusal as? DiskOperationError) ?? DiskOperationError.policyRefused(refusal.localizedDescription)
            setState(.failed(err.asHarborError()), for: drive.id)
            throw err.asHarborError()
        }

        do {
            if drive.mount != nil {
                setState(.unmounting(force: forceUnmount), for: drive.id)
                try await performWithBusyRetry {
                    try await controller.unmount(bsdName: drive.id, force: forceUnmount)
                }

                if let postUnmountRefusal = await revalidatePolicy() {
                    throw postUnmountRefusal
                }
            }

            setState(.ejecting, for: drive.id)
            try await performWithBusyRetry {
                try await controller.eject(wholeDiskBSDName: wholeBSD)
            }

            setState(.safeToRemove, for: drive.id)
        } catch let diskError as DiskOperationError {
            let harborError = diskError.asHarborError()
            setState(.failed(harborError), for: drive.id)
            throw harborError
        } catch {
            setState(.failed(error), for: drive.id)
            throw error
        }
    }

    private func performWithBusyRetry(operation: () async throws -> Void) async throws {
        var lastError: Error?
        for attempt in 1...retryPolicy.maxAttempts {
            let delay = retryPolicy.delayNanoseconds(forAttempt: attempt)
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            do {
                try await operation()
                return
            } catch let error as DiskOperationError where error.isBusy {
                lastError = error
                continue
            } catch {
                throw error
            }
        }
        throw lastError ?? DiskOperationError.unavailable(bsdName: "")
    }

    private func setState(_ newState: DriveTransitionState, for bsdName: String) {
        states[bsdName] = newState
        onStateChange(bsdName, newState)
    }
}

private final class OneShotContinuationBox: @unchecked Sendable {
    private let bsdName: String
    private let lock = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)

    init(bsdName: String, continuation: CheckedContinuation<Void, Error>) {
        self.bsdName = bsdName
        self.lock.withLock { $0 = continuation }
    }

    func complete(dissenter: DADissenter?) {
        let cont = lock.withLock { state -> CheckedContinuation<Void, Error>? in
            let current = state
            state = nil
            return current
        }
        guard let cont else { return }

        guard let dissenter else {
            cont.resume(returning: ())
            return
        }

        let status = DADissenterGetStatus(dissenter)
        let statusText = DADissenterGetStatusString(dissenter) as String?
        if status == DAReturn(kDAReturnBusy) {
            cont.resume(throwing: DiskOperationError.busy(
                bsdName: bsdName,
                status: status,
                detail: statusText ?? "macOS reported the volume is busy (kDAReturnBusy)."
            ))
        } else {
            let fallback = "macOS refused the operation (drive may be busy or access denied)."
            cont.resume(throwing: DiskOperationError.dissented(
                bsdName: bsdName,
                status: status,
                detail: statusText ?? fallback
            ))
        }
    }
}

private let daOperationCallback: @convention(c) (DADisk, DADissenter?, UnsafeMutableRawPointer?) -> Void = { _, dissenter, context in
    guard let context else { return }
    let box = Unmanaged<OneShotContinuationBox>.fromOpaque(context).takeRetainedValue()
    box.complete(dissenter: dissenter)
}

final class SystemDiskController: DiskArbitrationControlling, @unchecked Sendable {
    private struct Callbacks {
        var onUpsert: (@Sendable (String, [String: Any], [String: Any]) -> Void)?
        var onDisappeared: (@Sendable (String) -> Void)?
        var onMountApproval: (@Sendable (String, [String: Any]) -> String?)?
        var started = false
    }

    private let session: DASession?
    private let queue = DispatchQueue(label: "com.driveharbor.diskarbitration.session", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(initialState: Callbacks())

    var isAvailable: Bool { session != nil }

    init() {
        self.session = DASessionCreate(kCFAllocatorDefault)
    }

    deinit {
        stop()
    }

    func start(
        onDiskUpsert: @escaping @Sendable (String, [String: Any], [String: Any]) -> Void,
        onDiskDisappeared: @escaping @Sendable (String) -> Void,
        onMountApproval: @escaping @Sendable (String, [String: Any]) -> String?
    ) {
        guard let session else { return }
        let shouldStart = state.withLock { callbacks -> Bool in
            callbacks.onUpsert = onDiskUpsert
            callbacks.onDisappeared = onDiskDisappeared
            callbacks.onMountApproval = onMountApproval
            guard !callbacks.started else { return false }
            callbacks.started = true
            return true
        }
        guard shouldStart else { return }

        let context = Unmanaged.passUnretained(self).toOpaque()

        DARegisterDiskAppearedCallback(session, nil, { disk, ctx in
            guard let ctx else { return }
            Unmanaged<SystemDiskController>.fromOpaque(ctx).takeUnretainedValue().handleUpsert(disk)
        }, context)

        DARegisterDiskDescriptionChangedCallback(session, nil, nil, { disk, _, ctx in
            guard let ctx else { return }
            Unmanaged<SystemDiskController>.fromOpaque(ctx).takeUnretainedValue().handleUpsert(disk)
        }, context)

        DARegisterDiskDisappearedCallback(session, nil, { disk, ctx in
            guard let ctx, let raw = DADiskGetBSDName(disk) else { return }
            let bsd = String(cString: raw)
            let callback = Unmanaged<SystemDiskController>.fromOpaque(ctx).takeUnretainedValue().state.withLock { $0.onDisappeared }
            callback?(bsd)
        }, context)

        DARegisterDiskMountApprovalCallback(session, nil, { disk, ctx in
            guard let ctx, let desc = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
            let bsd = DADiskGetBSDName(disk).map { String(cString: $0) } ?? ""
            let callback = Unmanaged<SystemDiskController>.fromOpaque(ctx).takeUnretainedValue().state.withLock { $0.onMountApproval }
            guard let reason = callback?(bsd, desc) else { return nil }
            let dissenter = DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnNotPermitted), reason as CFString)
            return Unmanaged.passRetained(dissenter)
        }, context)

        DASessionSetDispatchQueue(session, queue)
    }

    func stop() {
        guard let session else { return }
        let wasStarted = state.withLock { callbacks -> Bool in
            let current = callbacks.started
            callbacks.started = false
            callbacks.onUpsert = nil
            callbacks.onDisappeared = nil
            callbacks.onMountApproval = nil
            return current
        }
        guard wasStarted else { return }
        DASessionSetDispatchQueue(session, nil)
    }

    func mount(bsdName: String) async throws {
        guard let session, let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else {
            throw DiskOperationError.unavailable(bsdName: bsdName)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotContinuationBox(bsdName: bsdName, continuation: continuation)
            let opaque = Unmanaged.passRetained(box).toOpaque()
            DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), daOperationCallback, opaque)
        }
    }

    func unmount(bsdName: String, force: Bool) async throws {
        guard let session, let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else {
            throw DiskOperationError.unavailable(bsdName: bsdName)
        }
        let options = force
            ? DADiskUnmountOptions(kDADiskUnmountOptionForce)
            : DADiskUnmountOptions(kDADiskUnmountOptionDefault)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotContinuationBox(bsdName: bsdName, continuation: continuation)
            let opaque = Unmanaged.passRetained(box).toOpaque()
            DADiskUnmount(disk, options, daOperationCallback, opaque)
        }
    }

    func eject(wholeDiskBSDName: String) async throws {
        guard let session, let whole = DADiskCreateFromBSDName(kCFAllocatorDefault, session, wholeDiskBSDName) else {
            throw DiskOperationError.unavailable(bsdName: wholeDiskBSDName)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotContinuationBox(bsdName: wholeDiskBSDName, continuation: continuation)
            let opaque = Unmanaged.passRetained(box).toOpaque()
            DADiskEject(whole, DADiskEjectOptions(kDADiskEjectOptionDefault), daOperationCallback, opaque)
        }
    }

    func fetchDiskInfo(bsdName: String) async -> [String: Any]? {
        await Task.detached(priority: .utility) {
            guard DiskService.validBSD(bsdName) else { return nil }
            guard let data = ReadOnlyProcess.run("/usr/sbin/diskutil", ["info", "-plist", bsdName]) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }.value
    }

    private func handleUpsert(_ disk: DADisk) {
        guard let raw = DADiskGetBSDName(disk),
              let desc = DADiskCopyDescription(disk) as? [String: Any] else { return }
        let wholeDesc = DADiskCopyWholeDisk(disk).flatMap { DADiskCopyDescription($0) as? [String: Any] } ?? desc
        let bsd = String(cString: raw)
        let callback = state.withLock { $0.onUpsert }
        callback?(bsd, desc, wholeDesc)
    }
}

final class MockDiskController: DiskArbitrationControlling, @unchecked Sendable {
    struct State {
        var available = true
        var mountHandler: (@Sendable (String) async throws -> Void)?
        var unmountHandler: (@Sendable (String, Bool) async throws -> Void)?
        var ejectHandler: (@Sendable (String) async throws -> Void)?
        var diskInfoByBSD: [String: [String: Any]] = [:]
        var onUpsert: (@Sendable (String, [String: Any], [String: Any]) -> Void)?
        var onDisappeared: (@Sendable (String) -> Void)?
        var onMountApproval: (@Sendable (String, [String: Any]) -> String?)?
        init() {}
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isAvailable: Bool {
        lock.withLock { $0.available }
    }

    init(configure: ((inout State) -> Void)? = nil) {
        if let configure {
            lock.withLock { configure(&$0) }
        }
    }

    func updateConfiguration(_ body: (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    func start(
        onDiskUpsert: @escaping @Sendable (String, [String: Any], [String: Any]) -> Void,
        onDiskDisappeared: @escaping @Sendable (String) -> Void,
        onMountApproval: @escaping @Sendable (String, [String: Any]) -> String?
    ) {
        lock.withLock {
            $0.onUpsert = onDiskUpsert
            $0.onDisappeared = onDiskDisappeared
            $0.onMountApproval = onMountApproval
        }
    }

    func stop() {
        lock.withLock {
            $0.onUpsert = nil
            $0.onDisappeared = nil
            $0.onMountApproval = nil
        }
    }

    func simulateDiskAppeared(bsdName: String, description: [String: Any], wholeDescription: [String: Any]? = nil) {
        let cb = lock.withLock { $0.onUpsert }
        cb?(bsdName, description, wholeDescription ?? description)
    }

    func simulateDiskDisappeared(bsdName: String) {
        let cb = lock.withLock { $0.onDisappeared }
        cb?(bsdName)
    }

    func simulateMountApproval(bsdName: String, description: [String: Any]) -> String? {
        let cb = lock.withLock { $0.onMountApproval }
        return cb?(bsdName, description)
    }

    func mount(bsdName: String) async throws {
        let handler = lock.withLock { $0.mountHandler }
        if let handler { try await handler(bsdName) }
    }

    func unmount(bsdName: String, force: Bool) async throws {
        let handler = lock.withLock { $0.unmountHandler }
        if let handler { try await handler(bsdName, force) }
    }

    func eject(wholeDiskBSDName: String) async throws {
        let handler = lock.withLock { $0.ejectHandler }
        if let handler { try await handler(wholeDiskBSDName) }
    }

    func fetchDiskInfo(bsdName: String) async -> [String: Any]? {
        lock.withLock { $0.diskInfoByBSD[bsdName] }
    }
}

final class DiskService: ObservableObject, @unchecked Sendable {
    private struct ApprovalGate {
        var enrolledUUIDs = Set<String>()
        var allowedMounts = Set<String>()
    }

    @Published var drives: [Drive] = []
    @Published var available = false
    @Published private(set) var transitionStates: [String: DriveTransitionState] = [:]

    var onChange: (() -> Void)?

    var enrolledUUIDs: Set<String> {
        get { approvalGate.withLock { $0.enrolledUUIDs } }
        set { approvalGate.withLock { $0.enrolledUUIDs = newValue } }
    }

    private let approvalGate = OSAllocatedUnfairLock(initialState: ApprovalGate())
    private let controller: DiskArbitrationControlling
    private let copyLockProbe: DiskCommandExecuting
    private var coordinator: DriveTransitionCoordinator!
    private var metadataPending = Set<String>()

    public convenience init() {
        self.init(controller: SystemDiskController(), retryPolicy: .default)
    }

    init(controller: DiskArbitrationControlling, retryPolicy: DiskRetryPolicy = .default,
         copyLockProbe: DiskCommandExecuting = LiveDiskCommandExecutor()) {
        self.controller = controller
        self.copyLockProbe = copyLockProbe
        self.available = controller.isAvailable
        self.coordinator = DriveTransitionCoordinator(retryPolicy: retryPolicy) { [weak self] bsdName, newState in
            DispatchQueue.main.async {
                self?.transitionStates[bsdName] = newState
            }
        }
    }

    deinit {
        controller.stop()
    }

    func start() {
        guard controller.isAvailable else { return }
        controller.start(
            onDiskUpsert: { [weak self] bsdName, desc, wholeDesc in
                DispatchQueue.main.async {
                    self?.handleUpsert(bsdName: bsdName, description: desc, wholeDescription: wholeDesc)
                }
            },
            onDiskDisappeared: { [weak self] bsdName in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.drives.removeAll { $0.id == bsdName }
                    self.transitionStates.removeValue(forKey: bsdName)
                    let coordinator = self.coordinator
                    Task { await coordinator?.reset(bsdName: bsdName) }
                    self.onChange?()
                }
            },
            onMountApproval: { [weak self] bsdName, desc in
                guard let self else { return nil }
                let snapshot = self.approvalGate.withLock { ($0.enrolledUUIDs, $0.allowedMounts) }
                return MountPolicy.mountVeto(
                    description: desc,
                    bsdName: bsdName,
                    enrolledUUIDs: snapshot.0,
                    allowedMounts: snapshot.1
                )
            }
        )
    }

    private func handleUpsert(bsdName id: String, description d: [String: Any], wholeDescription whole: [String: Any]) {
        guard d[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
              d[kDADiskDescriptionVolumeNetworkKey as String] as? Bool != true,
              d[kDADiskDescriptionVolumeMountableKey as String] as? Bool == true else { return }

        let previous = drives.first { $0.id == id }
        let guid = (whole[kDADiskDescriptionDeviceGUIDKey as String] as? Data)?.base64EncodedString() ?? ""
        let identity = DriveIdentity(
            volumeUUID: MountPolicy.uuidString(d[kDADiskDescriptionVolumeUUIDKey as String]),
            mediaUUID: MountPolicy.uuidString(d[kDADiskDescriptionMediaUUIDKey as String]),
            model: whole[kDADiskDescriptionDeviceModelKey as String] as? String ?? "External drive",
            size: (d[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.int64Value ?? 0,
            deviceGUID: guid
        )
        let mount = (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path
        let volumeKind = d[kDADiskDescriptionVolumeKindKey as String] as? String
        var drive = Drive(
            id: id,
            token: previous?.token ?? UUID(),
            name: d[kDADiskDescriptionVolumeNameKey as String] as? String ?? id,
            identity: identity,
            mount: mount,
            writable: d[kDADiskDescriptionMediaWritableKey as String] as? Bool == true,
            filesystemType: volumeKind
        )

        if let previous, previous.identity == identity {
            drive.physical = previous.physical
            drive.free = previous.free
            drive.capacity = previous.capacity
            drive.solidState = previous.solidState
            drive.filesystemType = volumeKind ?? previous.filesystemType
            drive.health = previous.health
            drive.metadataReady = previous.metadataReady
        }

        if let index = drives.firstIndex(where: { $0.id == id }) {
            drives[index] = drive
        } else {
            drives.append(drive)
        }
        drives.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if transitionStates[id] == nil {
            transitionStates[id] = .idle
        }

        if previous?.identity != identity || previous?.mount != mount || previous?.token != drive.token {
            onChange?()
        }
        if !drive.metadataReady || (previous?.mount != mount && mount != nil) {
            refresh(drive)
        }
    }

    func refresh(_ drive: Drive) {
        guard !metadataPending.contains(drive.id) else { return }
        metadataPending.insert(drive.id)
        let controller = self.controller

        Task {
            let result = await controller.fetchDiskInfo(bsdName: drive.id)
            await MainActor.run {
                self.metadataPending.remove(drive.id)
                guard let index = self.drives.firstIndex(where: {
                    $0.id == drive.id && $0.token == drive.token && $0.identity == drive.identity
                }), let info = result else { return }

                if self.drives[index].mount != drive.mount {
                    self.refresh(self.drives[index])
                    return
                }

                var parents: [String] = []
                if let stores = info["APFSPhysicalStores"] as? [[String: Any]] {
                    parents = stores.compactMap { ($0["APFSPhysicalStore"] as? String).flatMap(Self.wholeName) }
                } else if let parent = info["ParentWholeDisk"] as? String, Self.validBSD(parent) {
                    parents = [parent]
                }
                self.drives[index].physical = Array(Set(parents)).sorted()

                let volumeSize = (info["VolumeSize"] as? NSNumber)?.int64Value ?? 0
                self.drives[index].capacity = volumeSize > 0
                    ? volumeSize
                    : (info["APFSContainerSize"] as? NSNumber)?.int64Value ?? (info["TotalSize"] as? NSNumber)?.int64Value
                self.drives[index].free = (info["VolumeFreeSpace"] as? NSNumber)?.int64Value
                    ?? (info["APFSContainerFree"] as? NSNumber)?.int64Value
                self.drives[index].solidState = info["SolidState"] as? Bool
                if let fsType = (info["FilesystemType"] as? String) ?? (info["FilesystemName"] as? String), !fsType.isEmpty {
                    self.drives[index].filesystemType = fsType
                }
                if let writable = info["WritableVolume"] as? Bool {
                    self.drives[index].writable = writable
                }
                self.drives[index].health = (info["SMARTStatus"] as? String).map { "SMART: " + $0 }
                    ?? "Health unavailable via this connection"
                self.drives[index].metadataReady = !parents.isEmpty && info["Internal"] as? Bool == false
                self.onChange?()
            }
        }
    }

    func mount(_ drive: Drive, completion: @escaping (Result<Void, Error>) -> Void) {
        Task {
            do {
                try await mount(drive)
                await MainActor.run { completion(.success(())) }
            } catch {
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }

    func mount(_ drive: Drive) async throws {
        guard controller.isAvailable else {
            throw HarborError.unsafe("Drive unavailable.")
        }
        _ = approvalGate.withLock { $0.allowedMounts.insert(drive.id) }
        defer {
            _ = approvalGate.withLock { $0.allowedMounts.remove(drive.id) }
        }
        do {
            try await controller.mount(bsdName: drive.id)
            await coordinator.reset(bsdName: drive.id)
        } catch let diskError as DiskOperationError {
            throw diskError.asHarborError()
        }
    }

    func eject(_ drive: Drive, completion: @escaping (Result<Void, Error>) -> Void) {
        eject(drive, force: false, completion: completion)
    }

    func eject(_ drive: Drive, force: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        Task {
            do {
                try await eject(drive, force: force)
                await MainActor.run { completion(.success(())) }
            } catch {
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }

    func eject(_ drive: Drive, force: Bool = false) async throws {
        guard controller.isAvailable else {
            throw HarborError.unsafe("Physical drive mapping is uncertain. Ejection refused.")
        }
        try await coordinator.executeEject(
            drive: drive,
            forceUnmount: force,
            controller: controller,
            revalidatePolicy: { [weak self] in
                await MainActor.run { [weak self] in
                    guard let self else { return DiskOperationError.policyRefused("Drive unavailable.") }
                    let currentDrive = self.drives.first(where: { $0.id == drive.id }) ?? drive
                    if let locked = DiskService.siblingCopyLockRefusal(for: currentDrive, mountedDrives: self.drives, probe: self.copyLockProbe) {
                        return DiskOperationError.activeCopyLock(siblingPath: locked)
                    }
                    if let refusal = MountPolicy.ejectRefusal(for: currentDrive, mountedDrives: self.drives) {
                        return DiskOperationError.policyRefused(refusal)
                    }
                    return nil
                }
            }
        )
    }

    /// MJ-042: the active-copy veto. Before an eject on parent disk diskN, the
    /// drive's own mount and every mounted sibling sharing diskN are probed
    /// for `.ehdd_copy.lock` — the handshake external copy movers (MJ-002
    /// targeting /Volumes/EHDD_BACKUP) hold while a copy runs. A present lock
    /// vetoes the eject with .activeCopyLock(siblingPath:). Runs before
    /// MountPolicy.ejectRefusal so a locked volume reports the copy rather
    /// than the generic mounted-sibling message; it only ever adds vetoes.
    static func siblingCopyLockRefusal(for drive: Drive, mountedDrives: [Drive], probe: DiskCommandExecuting) -> String? {
        let parent = drive.physical.count == 1 ? drive.physical[0] : nil
        var mountsToProbe = [drive.mount].compactMap { $0 }
        for other in mountedDrives {
            guard let mount = other.mount, other.id != drive.id else { continue }
            guard let parent, other.physical.contains(parent) else { continue }
            mountsToProbe.append(mount)
        }
        for mount in mountsToProbe where probe.hasActiveCopyLock(mountPath: mount) {
            return mount
        }
        return nil
    }

    static func validBSD(_ name: String) -> Bool {
        name.range(of: "^disk[0-9]+(s[0-9]+)*$", options: .regularExpression) != nil
    }

    static func wholeName(_ name: String) -> String? {
        guard validBSD(name) else { return nil }
        guard let range = name.range(of: "^disk[0-9]+", options: .regularExpression) else { return nil }
        return String(name[range])
    }
}
