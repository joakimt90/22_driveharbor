import Testing
import Foundation
import Darwin
@testable import HarborCore

@Suite(.serialized)
final class SafetyTests {
    let sourceID = DriveIdentity(volumeUUID: "source", mediaUUID: "media-1", model: "Fixture", size: 1000)
    let targetID = DriveIdentity(volumeUUID: "target", mediaUUID: "media-2", model: "Fixture", size: 1000)
    var root: URL!
    var source: URL { root.appendingPathComponent("source") }
    var target: URL { root.appendingPathComponent("target") }
    var journals: URL { root.appendingPathComponent("journals") }
    init() throws {
        let base = ProcessInfo.processInfo.environment["HARBOR_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        root = base.appendingPathComponent("HarborFixture-" + UUID().uuidString)
        for url in [source, target, journals] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func write(_ text: String, _ name: String = "file.txt") throws { try Data(text.utf8).write(to: source.appendingPathComponent(name)) }
    func job(relative: String = "") -> CopyJob { CopyJob(source: sourceID, destination: targetID, sourceRelative: relative, title: "Fixture") }
    func run(_ job: CopyJob, control: WorkControl = WorkControl(), validate: () throws -> Void = {}, progress: (CopyProgress) throws -> Void = { _ in }) throws {
        try CopyEngine().run(job: job, sourceMount: source.path, destinationMount: target.path, journalDirectory: journals,
                             control: control, bytesPerSecond: 1024 * 1024 * 1024, validate: validate, progress: progress)
    }
    @Test func testCopyAndVerifyPreservesSourceAndDestination() throws {
        try write("preserved bytes")
        try Data("existing".utf8).write(to: target.appendingPathComponent("file.txt"))
        let work = job(); var last = 0
        try run(work, progress: { last = $0.verified })
        expectEqual(last, 1)
        expectEqual(try String(contentsOf: source.appendingPathComponent("file.txt")), "preserved bytes")
        expectEqual(try String(contentsOf: target.appendingPathComponent("file.txt")), "existing")
        expectEqual(try String(contentsOf: target.appendingPathComponent(work.outputName + "/file.txt")), "preserved bytes")
    }
    @Test func testEmptyAndNestedFolders() throws {
        try FileManager.default.createDirectory(at: source.appendingPathComponent("folder/empty"), withIntermediateDirectories: true)
        try write("nested", "folder/item")
        let work = job(); try run(work)
        expectTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName + "/folder/empty").path))
    }
    @Test func testExistingOutputFolderRefused() throws {
        try write("data"); let work = job()
        try FileManager.default.createDirectory(at: target.appendingPathComponent(work.outputName), withIntermediateDirectories: false)
        expectFailure(try run(work))
    }
    @Test func testSourceSymlinkRefusedBeforeOutput() throws {
        try write("data")
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("link"), withDestinationURL: source.appendingPathComponent("file.txt"))
        let work = job(); expectFailure(try run(work))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName).path))
    }
    @Test func testSourceAncestorSymlinkRefused() throws {
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("link"), withDestinationURL: target)
        expectFailure(try run(job(relative: "link")))
    }
    @Test func testUnsafeRelativePathsRefused() throws {
        for path in ["../file", "/etc", "a/../b", "a//b", "a/./b", "a/"] {
            expectFailure(try SafetyPolicy.relativeComponents(path))
        }
    }
    @Test func testAmbiguousOrChangedIdentityRefused() {
        expectFalse(SafetyPolicy.matching(sourceID, in: [sourceID, sourceID]))
        let changed = DriveIdentity(volumeUUID: "source", mediaUUID: "different", model: "Fixture", size: 1000)
        expectFalse(SafetyPolicy.matching(sourceID, in: [changed]))
        expectTrue(SafetyPolicy.matching(sourceID, in: [sourceID, targetID]))
    }
    @Test func testSameVolumeRefused() { expectFailure(try SafetyPolicy.validatePair(sourceID, sourceID)) }
    @Test func testInterruptedQueueRequiresReviewOnLoad() throws {
        let file = try StateFile(directory: journals)
        var state = HarborState(jobs: [job()]); state.jobs[0].state = .queued
        try file.save(state)
        let loaded = try file.load()
        expectEqual(loaded.jobs[0].state, .interrupted)
        expectTrue(loaded.jobs[0].needsReview)
    }
    @Test func testCorruptStateRefusesLoad() throws {
        try Data("invalid".utf8).write(to: journals.appendingPathComponent("state.json"))
        expectFailure(try StateFile(directory: journals).load())
    }
    @Test func testPauseAndResumeReverifiesCompletedFiles() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        var final = 0
        try run(work, progress: { final = $0.verified })
        expectEqual(final, 2)
    }
    @Test func testDestinationCorruptionStopsResume() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        try Data("tampered".utf8).write(to: target.appendingPathComponent(work.outputName + "/a"))
        expectFailure(try run(work))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName + "/b").path))
    }
    @Test func testChangedSourceStopsResume() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        try write("changed", "b")
        expectFailure(try run(work))
    }
    @Test func testDisconnectLeaseStopsBeforeWrite() throws {
        try write("data"); let work = job()
        expectFailure(try run(work, validate: { throw HarborError.unsafe("Disconnected") }))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName).path))
    }
    @Test func testUnownedDestinationFileNotOverwrittenOnResume() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        let collision = target.appendingPathComponent(work.outputName + "/b")
        try Data("foreign".utf8).write(to: collision)
        expectFailure(try run(work))
        expectEqual(try String(contentsOf: collision), "foreign")
    }
    @Test func testDestinationSymlinkNotFollowed() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent(work.outputName + "/b"), withDestinationURL: source.appendingPathComponent("b"))
        expectFailure(try run(work))
        expectEqual(try String(contentsOf: source.appendingPathComponent("b")), "second")
    }
    @Test func testSourceChangeDuringCopyDetected() throws {
        try write("before"); let work = job(); var changed = false
        expectFailure(try run(work, progress: { p in
            if p.phase == .copying, !changed { changed = true; try self.write("after") }
        }))
    }
    @Test func testReplacedOutputRootRefused() throws {
        try write("first", "a"); try write("second", "b")
        let work = job(); let control = WorkControl()
        expectFailure(try run(work, control: control, progress: { if $0.verified == 1 { control.pause() } }))
        let output = target.appendingPathComponent(work.outputName)
        try FileManager.default.moveItem(at: output, to: target.appendingPathComponent("retained-original"))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        expectFailure(try run(work))
        expectEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 0)
    }
    @Test func testMetadataAndResourceForkPreserved() throws {
        try write("data")
        let input = source.appendingPathComponent("file.txt")
        let attr = Data("resource-fork".utf8)
        let status = attr.withUnsafeBytes { setxattr(input.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0) }
        expectEqual(status, 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: input.path)
        let work = job(); try run(work)
        let output = target.appendingPathComponent(work.outputName + "/file.txt")
        var data = [UInt8](repeating: 0, count: 100)
        let size = getxattr(output.path, "com.apple.ResourceFork", &data, data.count, 0, 0)
        expectEqual(size, attr.count)
        expectEqual(Data(data.prefix(max(0, size))), attr)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
    }
    @Test func testIncompleteCheckpointLogRefused() throws {
        try write("data")
        let work = job(); try run(work)
        let events = journals.appendingPathComponent(work.id.uuidString + ".events")
        let handle = try FileHandle(forWritingTo: events); try handle.seekToEnd()
        try handle.write(contentsOf: Data("broken tail".utf8)); try handle.close()
        expectFailure(try run(work))
    }

    @Test func testSymlinkStateDirectoryRefused() throws {
        let alias = root.appendingPathComponent("state-link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: journals)
        expectFailure(try StateFile(directory: alias))
    }
    @Test func testVolumePathReplacementStopsWrites() throws {
        try write("data"); let work = job(); var moved = false
        expectFailure(try run(work, progress: { p in
            if p.phase == .copying, !moved {
                moved = true
                try FileManager.default.moveItem(at: self.source, to: self.root.appendingPathComponent("retained-source"))
                try FileManager.default.createDirectory(at: self.source, withIntermediateDirectories: false)
            }
        }))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName + "/file.txt").path))
    }

    // MARK: - Copy engine state persistence

    @Test func testStateRoundTripPreservesFieldsAndOrder() throws {
        let file = try StateFile(directory: journals)
        let pausedJob = job()
        let doneJob = job(relative: "done")
        var state = HarborState(enrollments: [Enrollment(identity: sourceID, name: "Fixture Drive")],
                                jobs: [pausedJob, doneJob])
        state.jobs[0].state = .paused
        state.jobs[1].state = .complete
        try file.save(state)

        let loaded = try file.load()
        expectEqual(loaded.schema, 1)
        expectEqual(loaded.enrollments.first?.name, "Fixture Drive")
        expectEqual(loaded.jobs.map(\.id), [pausedJob.id, doneJob.id])
        expectTrue(loaded.jobs[0].needsReview)
        expectEqual(loaded.jobs[1].state, JobState.complete)
    }

    @Test func testUnknownSchemaVersionRefusesLoad() throws {
        let file = try StateFile(directory: journals)
        try file.save(HarborState(jobs: [job()]))
        let path = journals.appendingPathComponent("state.json")
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
        object["schema"] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: path)
        expectFailure(try file.load())
    }

    @Test func testStateDirectoryIsProtected0700() throws {
        _ = try StateFile(directory: journals)
        let attributes = try FileManager.default.attributesOfItem(atPath: journals.path)
        expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    // MARK: - Unmounted / missing drive detection

    @Test func testMissingSourceMountRefusedBeforeAnyWrite() throws {
        try write("data")
        let work = job()
        let ghost = root.appendingPathComponent("unmounted-source")
        expectFailure(try CopyEngine().run(job: work, sourceMount: ghost.path, destinationMount: target.path,
                                            journalDirectory: journals, control: WorkControl(),
                                            validate: {}, progress: { _ in }))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName).path))
        expectFalse(FileManager.default.fileExists(atPath: journals.appendingPathComponent(work.id.uuidString + ".json").path))
    }

    @Test func testMissingDestinationMountRefusedBeforeAnyWrite() throws {
        try write("data")
        let work = job()
        let ghost = root.appendingPathComponent("unmounted-destination")
        expectFailure(try CopyEngine().run(job: work, sourceMount: source.path, destinationMount: ghost.path,
                                            journalDirectory: journals, control: WorkControl(),
                                            validate: {}, progress: { _ in }))
        expectFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(work.outputName).path))
    }

    @Test func testSafeDirectoryRefusesNonexistentPath() {
        expectFailure(try SafeDirectory(path: root.appendingPathComponent("never-mounted").path))
    }

    // MARK: - Read-only process safeguards

    @Test func testReadOnlyProcessCapturesStdoutOnSuccess() {
        let data = ReadOnlyProcess.run("/bin/echo", ["harbor-ready"])
        expectEqual(String(data: data ?? Data(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), "harbor-ready")
    }

    @Test func testReadOnlyProcessReturnsNilOnNonZeroExit() {
        expectTrue(ReadOnlyProcess.run("/usr/bin/false", []) == nil)
    }

    @Test func testReadOnlyProcessReturnsNilOnMissingBinary() {
        expectTrue(ReadOnlyProcess.run("/nonexistent/harbor-binary", ["x"]) == nil)
    }

}

private func expectEqual<T: Equatable>(_ value: @autoclosure () throws -> T, _ expected: T) {
    do { let actual = try value(); #expect(actual == expected) } catch { Issue.record(error) }
}
private func expectTrue(_ value: @autoclosure () -> Bool) { #expect(value()) }
private func expectFalse(_ value: @autoclosure () -> Bool) { #expect(!value()) }
private func expectFailure<T>(_ action: @autoclosure () throws -> T) {
    do { _ = try action(); Issue.record("Expected refusal but operation succeeded") } catch {}
}
