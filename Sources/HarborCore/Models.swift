import Foundation

public struct DriveIdentity: Codable, Hashable {
    public let volumeUUID: String
    public let mediaUUID: String
    public let model: String
    public let size: Int64
    public let deviceGUID: String
    public init(volumeUUID: String, mediaUUID: String, model: String, size: Int64, deviceGUID: String = "") {
        self.volumeUUID = volumeUUID; self.mediaUUID = mediaUUID
        self.model = model; self.size = size; self.deviceGUID = deviceGUID
    }
    public var canEnroll: Bool { !volumeUUID.isEmpty && size > 0 && (!mediaUUID.isEmpty || !deviceGUID.isEmpty) }
}

public enum JobState: String, Codable { case queued, copying, verifying, paused, interrupted, failed, complete }
public struct CopyJob: Codable, Identifiable {
    public let id: UUID
    public let source: DriveIdentity
    public let destination: DriveIdentity
    public let sourceRelative: String
    public let title: String
    public var state: JobState
    public var message: String
    public var verified: Int
    public var total: Int
    public var created: Date
    public var outputName: String { "Harbor-\(id.uuidString)" }
    public init(source: DriveIdentity, destination: DriveIdentity, sourceRelative: String, title: String) {
        id = UUID(); self.source = source; self.destination = destination
        self.sourceRelative = sourceRelative; self.title = title
        state = .queued; message = "Awaiting Start queue"; verified = 0; total = 0; created = Date()
    }
    public var needsReview: Bool { [.paused, .interrupted, .failed].contains(state) }
}

public struct Enrollment: Codable, Identifiable {
    public var id: String { identity.volumeUUID }
    public let identity: DriveIdentity
    public var name: String
    public init(identity: DriveIdentity, name: String) { self.identity = identity; self.name = name }
}

public struct HarborState: Codable {
    public let schema: Int
    public var enrollments: [Enrollment]
    public var jobs: [CopyJob]
    public init(enrollments: [Enrollment] = [], jobs: [CopyJob] = []) {
        schema = 1; self.enrollments = enrollments; self.jobs = jobs
    }
    public mutating func requireReviewAfterLaunch() {
        for i in jobs.indices where jobs[i].state != .complete {
            jobs[i].state = .interrupted
            jobs[i].message = "Review drives and destination, then resume explicitly."
        }
    }
}

public enum HarborError: LocalizedError {
    case unsafe(String), paused
    public var errorDescription: String? {
        switch self {
        case .unsafe(let detail): return detail
        case .paused: return "Checkpoint saved. Review before resuming."
        }
    }
}

public final class WorkControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public func pause() { lock.lock(); stopped = true; lock.unlock() }
    public func check() throws {
        lock.lock(); let stop = stopped; lock.unlock()
        if stop { throw HarborError.paused }
    }
}

public struct SafetyPolicy {
    public static func validatePair(_ source: DriveIdentity, _ destination: DriveIdentity) throws {
        guard source.canEnroll, destination.canEnroll, source.volumeUUID != destination.volumeUUID else {
            throw HarborError.unsafe("Use two distinct, identified external volumes.")
        }
    }
    public static func matching(_ identity: DriveIdentity, in candidates: [DriveIdentity]) -> Bool {
        candidates.filter { $0.volumeUUID == identity.volumeUUID }.count == 1 && candidates.contains(identity)
    }
    public static func relativeComponents(_ path: String) throws -> [String] {
        if path.isEmpty { return [] }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.hasPrefix("/"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw HarborError.unsafe("Unsafe relative path.")
        }
        return parts
    }
}
