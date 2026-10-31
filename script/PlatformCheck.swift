import Foundation
import DiskArbitration
import HarborCore
import Darwin

@main
struct PlatformCheck {
    static func wait(_ description: String, until condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(20)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        guard condition() else { throw HarborError.unsafe("Timed out: " + description) }
    }
    static func main() {
        setbuf(stdout, nil)
        do { try check() } catch { fputs("PLATFORM CHECK: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    static func check() throws {
        guard CommandLine.arguments.count == 3 else { throw HarborError.unsafe("Requires owned fixture mount and fixture name.") }
        let mount = CommandLine.arguments[1]; let name = CommandLine.arguments[2]
        guard name.hasPrefix("HarborFixture-"), mount.hasSuffix("/" + name) else { throw HarborError.unsafe("Not an owned fixture.") }
        let service = DiskService(); service.start()
        do {
            try wait("discover fixture") { service.drives.contains { $0.mount == mount && $0.name == name && $0.metadataReady } }
        } catch {
            for drive in service.drives { print("Observed: \(drive.id) \(drive.name) mount=\(drive.mount ?? "nil") mappingReady=\(drive.metadataReady) parents=\(drive.physical)") }
            let probe = DASessionCreate(nil)!
            if let disk = DADiskCreateFromVolumePath(nil, probe, URL(fileURLWithPath: mount) as CFURL) { print("Fixture DA description: \(String(describing: DADiskCopyDescription(disk)))") }
            throw error
        }
        guard let initial = service.drives.first(where: { $0.mount == mount && $0.name == name }), initial.identity.canEnroll else {
            throw HarborError.unsafe("Fixture identity not eligible.")
        }
        print("PASS discovery: \(initial.id), explicit external identity, physical mapping \(initial.physical)")
        service.enrolledUUIDs.insert(initial.identity.volumeUUID)
        let session = DASessionCreate(nil)!
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let disk = DADiskCreateFromBSDName(nil, session, initial.id)!
        let resultBox = ResultBox()
        func request(_ operation: (UnsafeMutableRawPointer) -> Void) throws -> Bool {
            resultBox.finished = false; resultBox.success = false
            operation(Unmanaged.passUnretained(resultBox).toOpaque())
            try wait("Disk Arbitration callback") { resultBox.finished }
            return resultBox.success
        }
        guard try request({ DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), resultCallback, $0) }) else {
            throw HarborError.unsafe("Fixture initial unmount failed.")
        }
        try wait("fixture unmount observation") { service.drives.first { $0.id == initial.id }?.mount == nil }
        guard try !request({ DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), resultCallback, $0) }) else {
            throw HarborError.unsafe("Enrolled automatic mount was not blocked.")
        }
        print("PASS automatic mount veto for enrolled volume")
        var mounted = false; var mountError: Error?
        service.mount(service.drives.first { $0.id == initial.id }!) { result in
            switch result { case .success: mounted = true; case .failure(let error): mountError = error }
        }
        try wait("explicit app mount") { mounted || mountError != nil }
        if let mountError { throw mountError }
        try wait("mount observation") { service.drives.first { $0.id == initial.id }?.mount != nil }
        print("PASS explicit mount through actual DiskService")
        let live = service.drives.first { $0.id == initial.id }!
        let file = URL(fileURLWithPath: live.mount!).appendingPathComponent("busy-probe.txt")
        try Data("disposable fixture only".utf8).write(to: file)
        let holder = open(file.path, O_RDONLY)
        guard holder >= 0 else { throw HarborError.unsafe("Could not hold fixture file.") }
        var holderOpen = true
        defer { if holderOpen { close(holder) } }
        var busyFinished = false; var refused = false
        service.eject(live) { result in
            if case .failure(let error) = result { refused = true; print("Busy refusal: \(error.localizedDescription)") }
            busyFinished = true
        }
        try wait("busy eject callback") { busyFinished }
        guard refused, FileManager.default.fileExists(atPath: file.path) else { throw HarborError.unsafe("Busy fixture was not safely refused.") }
        print("PASS busy-file ejection refused; original test file remains")
        close(holder); holderOpen = false
        var ejected = false; var ejectError: Error?
        service.eject(service.drives.first { $0.id == initial.id }!) { result in
            switch result { case .success: ejected = true; case .failure(let error): ejectError = error }
        }
        try wait("clean eject callback") { ejected || ejectError != nil }
        if let ejectError { throw ejectError }
        print("PASS normal unmount plus physical eject through actual DiskService")
    }
}
private final class ResultBox { var finished = false; var success = false }
private let resultCallback: DADiskUnmountCallback = { _, dissenter, pointer in
    guard let pointer else { return }
    let result = Unmanaged<ResultBox>.fromOpaque(pointer).takeUnretainedValue()
    result.success = dissenter == nil; result.finished = true
}
