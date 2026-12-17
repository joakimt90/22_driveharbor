import Foundation
import HarborCore

struct Drive: Identifiable {
    let id: String
    let token: UUID
    var name: String
    var identity: DriveIdentity
    var mount: String?
    var writable: Bool
    var physical: [String] = []
    var free: Int64?
    var capacity: Int64?
    var solidState: Bool?
    var filesystemType: String?
    var health = "Not assessed"
    var metadataReady = false
    var diskPath: String { "/dev/" + id }
}

final class SessionLease: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    func revoke() { lock.lock(); valid = false; lock.unlock() }
    func check() throws {
        lock.lock(); let good = valid; lock.unlock()
        if !good { throw HarborError.unsafe("Drive state changed. Review required before further writes.") }
    }
}
