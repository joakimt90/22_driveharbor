import Testing
import Foundation
import DiskArbitration
import HarborCore
@testable import DriveHarbor

/// Wave-2 coverage for the extracted mount-veto and eject-guard predicates —
/// the app's core safety promises, previously untested behind DiskArbitration.
@Suite
final class MountPolicyTests {
    // Production descriptions carry CFUUID objects; the enrolled set holds
    // the canonical string form of the same UUID.
    func canonicalUUID(_ raw: String) -> (object: CFUUID, enrolled: Set<String>) {
        let object = CFUUIDCreateFromString(nil, raw as CFString)!
        return (object, [MountPolicy.uuidString(object)])
    }

    func desc(_ raw: String, internalDisk: Bool = false, network: Bool? = nil) -> ([String: Any], Set<String>) {
        let (object, enrolled) = canonicalUUID(raw)
        var description: [String: Any] = [
            kDADiskDescriptionDeviceInternalKey as String: internalDisk,
            kDADiskDescriptionVolumeUUIDKey as String: object,
        ]
        if let network { description[kDADiskDescriptionVolumeNetworkKey as String] = network }
        return (description, enrolled)
    }

    func drive(id: String = "disk4", mount: String? = "/Volumes/A",
               physical: [String] = ["disk3"], metadataReady: Bool = true) -> Drive {
        var drive = Drive(id: id, token: UUID(), name: "A",
                          identity: DriveIdentity(volumeUUID: "vol-a", mediaUUID: "media-a",
                                                  model: "Fixture", size: 1000),
                          mount: mount, writable: true)
        drive.physical = physical
        drive.metadataReady = metadataReady
        return drive
    }

    // ── auto-mount veto ──────────────────────────────────────────────────────
    @Test func internalDiskIsNeverVetoed() {
        let (description, enrolled) = desc("DEADBEEF-1234-5678-9012-ABCDEF000001", internalDisk: true)
        #expect(MountPolicy.mountVeto(description: description, bsdName: "disk4",
                                     enrolledUUIDs: enrolled, allowedMounts: []) == nil)
    }

    @Test func networkVolumeIsNeverVetoed() {
        let (description, enrolled) = desc("DEADBEEF-1234-5678-9012-ABCDEF000002", network: true)
        #expect(MountPolicy.mountVeto(description: description, bsdName: "disk4",
                                     enrolledUUIDs: enrolled, allowedMounts: []) == nil)
    }

    @Test func unenrolledVolumeMayAutoMount() {
        let (description, _) = desc("DEADBEEF-1234-5678-9012-ABCDEF000003")
        #expect(MountPolicy.mountVeto(description: description, bsdName: "disk4",
                                     enrolledUUIDs: [], allowedMounts: []) == nil)
    }

    @Test func enrolledVolumeOutsideAppMountPathIsVetoed() {
        let (description, enrolled) = desc("DEADBEEF-1234-5678-9012-ABCDEF000001")
        let veto = MountPolicy.mountVeto(description: description, bsdName: "disk4",
                                         enrolledUUIDs: enrolled, allowedMounts: [])
        #expect(veto == "Mount through Drive Harbor after review.")
    }

    @Test func enrolledVolumeThroughAppMountPathIsAllowed() {
        let (description, enrolled) = desc("DEADBEEF-1234-5678-9012-ABCDEF000001")
        #expect(MountPolicy.mountVeto(description: description, bsdName: "disk4",
                                     enrolledUUIDs: enrolled, allowedMounts: ["disk4"]) == nil)
    }

    @Test func garbageUUIDInDescriptionIsTreatedAsUnenrolled() {
        let desc: [String: Any] = [kDADiskDescriptionDeviceInternalKey as String: false,
                                   kDADiskDescriptionVolumeUUIDKey as String: NSObject()]
        #expect(MountPolicy.mountVeto(description: desc, bsdName: "disk4",
                                     enrolledUUIDs: ["vol-a"], allowedMounts: []) == nil)
    }

    // ── eject guard ──────────────────────────────────────────────────────────
    @Test func ejectRefusedWhenMetadataNotReady() {
        let target = drive(metadataReady: false)
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [target]) !=
                nil)
    }

    @Test func ejectRefusedWhenMultiplePhysicalStores() {
        let target = drive(physical: ["disk3", "disk5"])
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [target]) != nil)
    }

    @Test func ejectRefusedWhenMountedSiblingSharesPhysicalStore() {
        let target = drive(id: "disk4", physical: ["disk3"])
        let sibling = drive(id: "disk5", physical: ["disk3"])
        let refusal = MountPolicy.ejectRefusal(for: target, mountedDrives: [target, sibling])
        #expect(refusal == "Another volume is mounted, or its physical mapping is unknown. Unmount it in Finder first.")
    }

    @Test func ejectRefusedWhenMountedSiblingHasUnknownMapping() {
        let target = drive(id: "disk4", physical: ["disk3"])
        let sibling = drive(id: "disk5", physical: [], metadataReady: false)
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [target, sibling]) != nil)
    }

    @Test func unmountedSiblingDoesNotBlockEject() {
        let target = drive(id: "disk4", physical: ["disk3"])
        let sibling = drive(id: "disk5", mount: nil, physical: ["disk3"])
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [target, sibling]) == nil)
    }

    @Test func cleanSingleVolumeEjectIsAllowed() {
        let target = drive(id: "disk4", physical: ["disk3"])
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [target]) == nil)
    }

    @Test func ejectedDriveItselfDoesNotCountAsSibling() {
        let target = drive(id: "disk4", physical: ["disk3"])
        let unmountedTarget = drive(id: "disk4", mount: nil, physical: ["disk3"])
        #expect(MountPolicy.ejectRefusal(for: target, mountedDrives: [unmountedTarget]) == nil)
    }
}
