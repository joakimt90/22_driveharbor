import Foundation
import Combine
import DiskArbitration
import HarborCore

private func uuidString(_ value: Any?) -> String {
    guard let value else { return "" }
    let ref = value as CFTypeRef
    guard CFGetTypeID(ref) == CFUUIDGetTypeID() else { return "" }
    return CFUUIDCreateString(nil, unsafeBitCast(ref, to: CFUUID.self)) as String
}

private final class DiskCompletion {
    let callback: (Result<Void, Error>) -> Void
    init(_ callback: @escaping (Result<Void, Error>) -> Void) { self.callback = callback }
}
private let completed: DADiskUnmountCallback = { _, dissenter, context in
    guard let context else { return }
    let box = Unmanaged<DiskCompletion>.fromOpaque(context).takeRetainedValue()
    if let dissenter {
        let detail = DADissenterGetStatusString(dissenter) as String? ?? "macOS refused the operation (drive may be busy or access denied)."
        box.callback(.failure(HarborError.unsafe(detail)))
    } else { box.callback(.success(())) }
}

final class DiskService: ObservableObject {
    @Published var drives: [Drive] = []
    @Published var available = false
    var onChange: (() -> Void)?
    var enrolledUUIDs = Set<String>()
    private var allowedMounts = Set<String>()
    private let session: DASession?
    private var metadataPending = Set<String>()
    init() {
        session = DASessionCreate(nil)
        guard session != nil else { return }
        available = true
    }
    func start() {
        guard let session else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { disk, ctx in
            guard let ctx else { return }
            Unmanaged<DiskService>.fromOpaque(ctx).takeUnretainedValue().update(disk)
        }, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, { disk, _, ctx in
            guard let ctx else { return }
            Unmanaged<DiskService>.fromOpaque(ctx).takeUnretainedValue().update(disk)
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, ctx in
            guard let ctx, let raw = DADiskGetBSDName(disk) else { return }
            let service = Unmanaged<DiskService>.fromOpaque(ctx).takeUnretainedValue()
            let name = String(cString: raw)
            service.drives.removeAll { $0.id == name }
            service.onChange?()
        }, context)
        DARegisterDiskMountApprovalCallback(session, nil, { disk, ctx in
            guard let ctx, let desc = DADiskCopyDescription(disk) as? [String: Any],
                  desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
                  desc[kDADiskDescriptionVolumeNetworkKey as String] as? Bool != true else { return nil }
            let service = Unmanaged<DiskService>.fromOpaque(ctx).takeUnretainedValue()
            let uuid = uuidString(desc[kDADiskDescriptionVolumeUUIDKey as String])
            if service.enrolledUUIDs.contains(uuid), !service.allowedMounts.contains(DADiskGetBSDName(disk).map { String(cString: $0) } ?? "") {
                return Unmanaged.passRetained(DADissenterCreate(nil, DAReturn(kDAReturnNotPermitted), "Mount through Drive Harbor after review." as CFString))
            }
            return nil
        }, context)
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }
    private func update(_ disk: DADisk) {
        guard let raw = DADiskGetBSDName(disk), let d = DADiskCopyDescription(disk) as? [String: Any],
              d[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
              d[kDADiskDescriptionVolumeNetworkKey as String] as? Bool != true,
              d[kDADiskDescriptionVolumeMountableKey as String] as? Bool == true else { return }
        let id = String(cString: raw)
        let previous = drives.first { $0.id == id }
        let whole = DADiskCopyWholeDisk(disk).flatMap { DADiskCopyDescription($0) as? [String: Any] } ?? d
        let guid = (whole[kDADiskDescriptionDeviceGUIDKey as String] as? Data)?.base64EncodedString() ?? ""
        let identity = DriveIdentity(volumeUUID: uuidString(d[kDADiskDescriptionVolumeUUIDKey as String]),
                                     mediaUUID: uuidString(d[kDADiskDescriptionMediaUUIDKey as String]),
                                     model: whole[kDADiskDescriptionDeviceModelKey as String] as? String ?? "External drive",
                                     size: (d[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.int64Value ?? 0,
                                     deviceGUID: guid)
        let mount = (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path
        var drive = Drive(id: id, token: previous?.token ?? UUID(),
                          name: d[kDADiskDescriptionVolumeNameKey as String] as? String ?? id,
                          identity: identity, mount: mount,
                          writable: d[kDADiskDescriptionMediaWritableKey as String] as? Bool == true)
        if let previous, previous.identity == identity {
            drive.physical = previous.physical; drive.free = previous.free; drive.capacity = previous.capacity
            drive.solidState = previous.solidState; drive.health = previous.health; drive.metadataReady = previous.metadataReady
        }
        if let index = drives.firstIndex(where: { $0.id == id }) { drives[index] = drive } else { drives.append(drive) }
        drives.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if previous?.identity != identity || previous?.mount != mount || previous?.token != drive.token { onChange?() }
        if !drive.metadataReady || (previous?.mount != mount && mount != nil) { refresh(drive) }
    }
    func refresh(_ drive: Drive) {
        guard !metadataPending.contains(drive.id) else { return }
        metadataPending.insert(drive.id)
        DispatchQueue.global(qos: .utility).async {
            let result = Self.info(drive.id)
            DispatchQueue.main.async {
                self.metadataPending.remove(drive.id)
                guard let index = self.drives.firstIndex(where: { $0.id == drive.id && $0.token == drive.token && $0.identity == drive.identity }), let info = result else { return }
                if self.drives[index].mount != drive.mount {
                    self.refresh(self.drives[index]); return
                }
                var parents: [String] = []
                if let stores = info["APFSPhysicalStores"] as? [[String: Any]] {
                    parents = stores.compactMap { ($0["APFSPhysicalStore"] as? String).flatMap(Self.wholeName) }
                } else if let parent = info["ParentWholeDisk"] as? String, Self.validBSD(parent) { parents = [parent] }
                self.drives[index].physical = Array(Set(parents)).sorted()
                let volumeSize = (info["VolumeSize"] as? NSNumber)?.int64Value ?? 0
                self.drives[index].capacity = volumeSize > 0 ? volumeSize : (info["APFSContainerSize"] as? NSNumber)?.int64Value ?? (info["TotalSize"] as? NSNumber)?.int64Value
                self.drives[index].free = (info["VolumeFreeSpace"] as? NSNumber)?.int64Value ?? (info["APFSContainerFree"] as? NSNumber)?.int64Value
                self.drives[index].solidState = info["SolidState"] as? Bool
                if let writable = info["WritableVolume"] as? Bool { self.drives[index].writable = writable }
                self.drives[index].health = (info["SMARTStatus"] as? String).map { "SMART: " + $0 } ?? "Health unavailable via this connection"
                self.drives[index].metadataReady = !parents.isEmpty && info["Internal"] as? Bool == false
            }
        }
    }
    private static func validBSD(_ name: String) -> Bool { name.range(of: "^disk[0-9]+(s[0-9]+)*$", options: .regularExpression) != nil }
    private static func wholeName(_ name: String) -> String? {
        guard validBSD(name) else { return nil }
        guard let range = name.range(of: "^disk[0-9]+", options: .regularExpression) else { return nil }
        return String(name[range])
    }
    private static func info(_ id: String) -> [String: Any]? {
        guard validBSD(id) else { return nil }
        guard let data = ReadOnlyProcess.run("/usr/sbin/diskutil", ["info", "-plist", id]) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }
    func mount(_ drive: Drive, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let session, let disk = DADiskCreateFromBSDName(nil, session, drive.id) else {
            completion(.failure(HarborError.unsafe("Drive unavailable."))); return
        }
        allowedMounts.insert(drive.id)
        let box = DiskCompletion { result in
            self.allowedMounts.remove(drive.id); completion(result)
        }
        DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), completed, Unmanaged.passRetained(box).toOpaque())
    }
    func eject(_ drive: Drive, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let session, drive.metadataReady, drive.physical.count == 1,
              let disk = DADiskCreateFromBSDName(nil, session, drive.id),
              let whole = DADiskCreateFromBSDName(nil, session, drive.physical[0]) else {
            completion(.failure(HarborError.unsafe("Physical drive mapping is uncertain. Ejection refused."))); return
        }
        guard !drives.contains(where: { $0.id != drive.id && $0.mount != nil && (!$0.metadataReady || !Set($0.physical).isDisjoint(with: drive.physical)) }) else {
            completion(.failure(HarborError.unsafe("Another volume is mounted, or its physical mapping is unknown. Unmount it in Finder first."))); return
        }
        let ejectWhole: (Result<Void, Error>) -> Void = { result in
            switch result {
            case .failure: completion(result)
            case .success:
                DADiskEject(whole, DADiskEjectOptions(kDADiskEjectOptionDefault), completed,
                            Unmanaged.passRetained(DiskCompletion(completion)).toOpaque())
            }
        }
        if drive.mount == nil { ejectWhole(.success(())) }
        else {
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), completed,
                          Unmanaged.passRetained(DiskCompletion(ejectWhole)).toOpaque())
        }
    }
}
