import Foundation
import DiskArbitration

/// Pure safety predicates extracted from DiskService so the auto-mount veto
/// and the safe-eject guards are unit-testable without a DiskArbitration
/// session. DiskService applies these verbatim; the strings here are the
/// exact refusals users see.
enum MountPolicy {
    /// Returns the dissent reason when macOS may not auto-mount a volume,
    /// nil when the mount is allowed. Enrolled volumes must come back through
    /// the app's own mount path (the allowed set), never auto-mount.
    static func mountVeto(description: [String: Any], bsdName: String,
                          enrolledUUIDs: Set<String>, allowedMounts: Set<String>) -> String? {
        guard description[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
              description[kDADiskDescriptionVolumeNetworkKey as String] as? Bool != true else { return nil }
        let uuid = uuidString(description[kDADiskDescriptionVolumeUUIDKey as String])
        guard enrolledUUIDs.contains(uuid), !allowedMounts.contains(bsdName) else { return nil }
        return "Mount through Drive Harbor after review."
    }

    /// Returns the refusal reason when a drive must not be ejected, nil when
    /// the eject may proceed. Requires a single, freshly mapped physical store
    /// and no mounted sibling sharing that hardware.
    static func ejectRefusal(for drive: Drive, mountedDrives: [Drive]) -> String? {
        guard drive.metadataReady, drive.physical.count == 1 else {
            return "Physical drive mapping is uncertain. Ejection refused."
        }
        let siblings = mountedDrives.contains { other in
            guard other.id != drive.id, other.mount != nil else { return false }
            return !other.metadataReady || !Set(other.physical).isDisjoint(with: drive.physical)
        }
        if siblings {
            return "Another volume is mounted, or its physical mapping is unknown. Unmount it in Finder first."
        }
        return nil
    }

    static func uuidString(_ value: Any?) -> String {
        guard let value else { return "" }
        let ref = value as CFTypeRef
        guard CFGetTypeID(ref) == CFUUIDGetTypeID() else { return "" }
        return CFUUIDCreateString(nil, unsafeBitCast(ref, to: CFUUID.self)) as String
    }
}
