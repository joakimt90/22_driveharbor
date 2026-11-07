import Foundation
import HarborCore

/// One disk/volume row as reported by `diskutil list -plist`.
public struct DiskInfo: Sendable, Equatable {
    public let bsdName: String
    public let volumeName: String?
    public let mountPath: String?
    public let parentBSDName: String?
    public let sizeBytes: Int64?

    public init(bsdName: String, volumeName: String?, mountPath: String?,
                parentBSDName: String?, sizeBytes: Int64?) {
        self.bsdName = bsdName
        self.volumeName = volumeName
        self.mountPath = mountPath
        self.parentBSDName = parentBSDName
        self.sizeBytes = sizeBytes
    }
}

/// MJ-042 convention: an external copy in progress places this marker file at
/// the root of the volume it writes to (e.g. /Volumes/EHDD_BACKUP/.ehdd_copy.lock).
/// Copy movers create it on copy start and remove it on completion, so its
/// presence is the "do not unmount this volume" handshake between the fleet
/// (MJ-002) and this app's eject orchestration.
public enum HarborCopyLock {
    public static let fileName = ".ehdd_copy.lock"

    public static func lockPath(forMount mountPath: String) -> String {
        mountPath.hasSuffix("/") ? mountPath + fileName : mountPath + "/" + fileName
    }
}

/// MJ-042 seam: the disk-level commands the queue layer needs, extracted so
/// progression, debouncing and copy-lock vetoes can be driven by a mock
/// executor in tests. The production eject path keeps its DiskArbitration
/// controller; DiskService uses the executor's copy-lock probe, and the
/// unmount/eject members are the diskutil-backed fallback for callers that
/// need plain Process semantics.
public protocol DiskCommandExecuting: Sendable {
    func listDisks() throws -> [DiskInfo]
    func unmount(diskIdentifier: String) throws -> Bool
    func eject(parentDiskIdentifier: String) throws -> Bool
    func hasActiveCopyLock(mountPath: String) -> Bool
}

/// The live executor: shells out to /usr/sbin/diskutil via the injected
/// process runner (ReadOnlyProcess by default) and checks the copy-lock
/// marker with FileManager. Tests inject a recording runner, so no test ever
/// executes a real diskutil command.
public struct LiveDiskCommandExecutor: DiskCommandExecuting {
    public static let diskUtilPath = "/usr/sbin/diskutil"

    let runProcess: @Sendable (String, [String]) -> Data?

    public init(runProcess: @escaping @Sendable (String, [String]) -> Data? = ReadOnlyProcess.run) {
        self.runProcess = runProcess
    }

    public func listDisks() throws -> [DiskInfo] {
        guard let data = runProcess(Self.diskUtilPath, ["list", "-plist"]) else {
            throw HarborError.unsafe("diskutil list failed or returned no data.")
        }
        return try Self.parseDiskUtilList(data)
    }

    public func unmount(diskIdentifier: String) throws -> Bool {
        guard DiskService.validBSD(diskIdentifier) else {
            throw HarborError.unsafe("Refusing to unmount a non-BSD identifier.")
        }
        guard runProcess(Self.diskUtilPath, ["unmount", diskIdentifier]) != nil else {
            throw HarborError.unsafe("diskutil unmount \(diskIdentifier) failed.")
        }
        return true
    }

    public func eject(parentDiskIdentifier: String) throws -> Bool {
        guard DiskService.validBSD(parentDiskIdentifier) else {
            throw HarborError.unsafe("Refusing to eject a non-BSD identifier.")
        }
        guard runProcess(Self.diskUtilPath, ["eject", parentDiskIdentifier]) != nil else {
            throw HarborError.unsafe("diskutil eject \(parentDiskIdentifier) failed.")
        }
        return true
    }

    public func hasActiveCopyLock(mountPath: String) -> Bool {
        FileManager.default.fileExists(atPath: HarborCopyLock.lockPath(forMount: mountPath))
    }

    /// Parses `diskutil list -plist` output. Whole disks carry their partitions
    /// in a nested "Partitions" array; each child keeps its parent's BSD name.
    static func parseDiskUtilList(_ data: Data) throws -> [DiskInfo] {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let entries = plist as? [String: Any],
              let disks = entries["AllDisksAndPartitions"] as? [[String: Any]] else {
            throw HarborError.unsafe("diskutil list -plist returned an unexpected shape.")
        }
        var infos: [DiskInfo] = []
        for disk in disks {
            guard let bsd = disk["DeviceIdentifier"] as? String else { continue }
            infos.append(DiskInfo(
                bsdName: bsd,
                volumeName: disk["VolumeName"] as? String,
                mountPath: disk["MountPoint"] as? String,
                parentBSDName: nil,
                sizeBytes: (disk["TotalSize"] as? NSNumber)?.int64Value
            ))
            for partition in disk["Partitions"] as? [[String: Any]] ?? [] {
                guard let partBSD = partition["DeviceIdentifier"] as? String else { continue }
                infos.append(DiskInfo(
                    bsdName: partBSD,
                    volumeName: partition["VolumeName"] as? String,
                    mountPath: partition["MountPoint"] as? String,
                    parentBSDName: bsd,
                    sizeBytes: (partition["Size"] as? NSNumber)?.int64Value
                ))
            }
        }
        return infos
    }
}
