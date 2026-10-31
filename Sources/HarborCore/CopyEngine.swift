import Foundation
import CryptoKit
import Darwin

private struct Journal: Codable {
    let jobID: UUID
    let source: DriveIdentity
    let destination: DriveIdentity
    let sourceRelative: String
    let entries: [ManifestEntry]
    var reserved: Bool
    var outputInode: UInt64? = nil
    var verified: [String: String]
    var inFlight: [String: String]
}

private struct CheckpointEvent: Codable {
    let path: String
    let stage: String?
    let hash: String?
}

private func appendCheckpoint(_ event: CheckpointEvent, to url: URL) throws {
    var data = try JSONEncoder().encode(event); data.append(10)
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw HarborError.unsafe("Cannot save checkpoint.") }
    defer { close(fd) }
    try data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            guard count > 0 else { throw HarborError.unsafe("Checkpoint write failed.") }
            offset += count
        }
    }
    guard fsync(fd) == 0 else { throw HarborError.unsafe("Checkpoint sync failed.") }
}

public struct CopyProgress {
    public let verified: Int
    public let total: Int
    public let file: String
    public let phase: JobState
}

public final class CopyEngine {
    public init() {}
    public func run(job: CopyJob, sourceMount: String, destinationMount: String, journalDirectory: URL,
                    control: WorkControl, bytesPerSecond: Int = 10 * 1024 * 1024,
                    validate: () throws -> Void, progress: (CopyProgress) throws -> Void) throws {
        try SafetyPolicy.validatePair(job.source, job.destination)
        guard bytesPerSecond > 0 else { throw HarborError.unsafe("Invalid rate limit.") }
        try validate(); try control.check()
        let sourceVolume = try SafeDirectory(path: sourceMount)
        let destinationVolume = try SafeDirectory(path: destinationMount)
        guard sourceVolume.device != destinationVolume.device || sourceMount != destinationMount else {
            throw HarborError.unsafe("Source and destination must be distinct volumes.")
        }
        let source = try sourceVolume.descend(SafetyPolicy.relativeComponents(job.sourceRelative))
        func validateVolumes() throws {
            try validate()
            try sourceVolume.checkPath(sourceMount)
            try destinationVolume.checkPath(destinationMount)
        }
        let journalURL = journalDirectory.appendingPathComponent(job.id.uuidString + ".json")
        var journal: Journal
        let eventsURL = journalDirectory.appendingPathComponent(job.id.uuidString + ".events")
        let fresh = !FileManager.default.fileExists(atPath: journalURL.path)
        if fresh {
            let entries = try snapshot(source, control: control, validate: validateVolumes)
            journal = Journal(jobID: job.id, source: job.source, destination: job.destination,
                              sourceRelative: job.sourceRelative, entries: entries, reserved: false, verified: [:], inFlight: [:])
            try durableJSON(journal, to: journalURL)
        } else {
            journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
            guard journal.jobID == job.id, journal.source == job.source, journal.destination == job.destination,
                  journal.sourceRelative == job.sourceRelative else { throw HarborError.unsafe("Checkpoint identity mismatch.") }
            guard try snapshot(source, control: control, validate: validateVolumes) == journal.entries else {
                throw HarborError.unsafe("Source changed since checkpoint. Create a new job; existing output is retained.")
            }
        }
        if FileManager.default.fileExists(atPath: eventsURL.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: eventsURL.path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 32 * 1024 * 1024 else {
                throw HarborError.unsafe("Checkpoint history limit reached. Review required.")
            }
            let events = try Data(contentsOf: eventsURL)
            guard events.isEmpty || events.last == 10 else { throw HarborError.unsafe("Incomplete checkpoint log. Review required; no writes performed.") }
            for line in events.split(separator: 10) {
                let event = try JSONDecoder().decode(CheckpointEvent.self, from: Data(line))
                if let hash = event.hash { journal.verified[event.path] = hash; journal.inFlight.removeValue(forKey: event.path) }
                else if let stage = event.stage { journal.inFlight[event.path] = stage }
            }
        }
        try validateVolumes(); try control.check()
        if !journal.reserved {
            guard mkdirat(destinationVolume.fd, job.outputName, 0o700) == 0 else {
                throw HarborError.unsafe("Output folder already exists or cannot be created. Nothing overwritten.")
            }
            try destinationVolume.sync()
            let reserved = try SafeDirectory(parent: destinationVolume.fd, name: job.outputName, device: destinationVolume.device)
            journal.reserved = true; journal.outputInode = UInt64(reserved.inode)
            try durableJSON(journal, to: journalURL)
        }
        let output = try SafeDirectory(parent: destinationVolume.fd, name: job.outputName, device: destinationVolume.device)
        guard journal.outputInode == UInt64(output.inode) else {
            throw HarborError.unsafe("Output directory identity changed. Review required; no writes performed.")
        }
        let total = journal.entries.filter { !$0.directory }.count
        var checked = 0
        for entry in journal.entries {
            try control.check(); try validateVolumes()
            let components = try SafetyPolicy.relativeComponents(entry.path)
            if entry.directory {
                _ = try output.descend(components, create: true)
                continue
            }
            let name = components.last!
            let parents = Array(components.dropLast())
            let sourceParent = try source.descend(parents)
            let targetParent = try output.descend(parents, create: true)
            let sourceFD = try sourceParent.regularFile(name)
            defer { close(sourceFD) }
            var before = stat()
            guard fstat(sourceFD, &before) == 0, FileStamp(before) == entry.stamp else { throw HarborError.unsafe("Source file changed: \(entry.path)") }
            try progress(CopyProgress(verified: checked, total: total, file: entry.path, phase: .copying))
            let sourceHash: String
            if targetParent.exists(name) {
                guard journal.verified[entry.path] != nil || journal.inFlight[entry.path] != nil else {
                    throw HarborError.unsafe("Unowned destination file exists. Nothing overwritten: \(entry.path)")
                }
                sourceHash = try hash(sourceFD, control: control, rate: bytesPerSecond, validate: validateVolumes)
            } else {
                guard journal.verified[entry.path] == nil else { throw HarborError.unsafe("Previously verified output is missing. Review required.") }
                let stage = "Harbor-partial-" + UUID().uuidString
                journal.inFlight[entry.path] = stage
                try appendCheckpoint(CheckpointEvent(path: entry.path, stage: stage, hash: nil), to: eventsURL)
                let targetFD = openat(targetParent.fd, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard targetFD >= 0 else { throw HarborError.unsafe("Cannot reserve a new partial file.") }
                _ = fcntl(targetFD, F_NOCACHE, 1)
                do {
                    sourceHash = try transfer(sourceFD, targetFD, control: control, rate: bytesPerSecond, validate: validateVolumes)
                    guard fcopyfile(sourceFD, targetFD, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                        throw HarborError.unsafe("File metadata copy failed. Partial retained: \(entry.path)")
                    }
                    guard fsync(targetFD) == 0 else { throw HarborError.unsafe("Destination flush failed.") }
                } catch { close(targetFD); throw error }
                close(targetFD)
                try control.check(); try validateVolumes()
                guard renameatx_np(targetParent.fd, stage, targetParent.fd, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw HarborError.unsafe("Destination appeared or publish failed. Nothing overwritten.")
                }
                try targetParent.sync()
            }
            try progress(CopyProgress(verified: checked, total: total, file: entry.path, phase: .verifying))
            let verifyFD = try targetParent.regularFile(name)
            let destinationHash: String
            do { destinationHash = try hash(verifyFD, control: control, rate: bytesPerSecond, validate: validateVolumes) }
            catch { close(verifyFD); throw error }
            close(verifyFD)
            var after = stat()
            guard fstat(sourceFD, &after) == 0, FileStamp(after) == entry.stamp, sourceHash == destinationHash,
                  journal.verified[entry.path].map({ $0 == sourceHash }) ?? true else {
                throw HarborError.unsafe("Verification failed: \(entry.path). Output retained; no further writes.")
            }
            journal.verified[entry.path] = sourceHash
            journal.inFlight.removeValue(forKey: entry.path)
            try appendCheckpoint(CheckpointEvent(path: entry.path, stage: nil, hash: sourceHash), to: eventsURL)
            checked += 1
            try progress(CopyProgress(verified: checked, total: total, file: entry.path, phase: .verifying))
        }
        guard try snapshot(source, control: control, validate: validateVolumes) == journal.entries else {
            throw HarborError.unsafe("Source changed during copy. Review required.")
        }
        for entry in journal.entries.reversed() where entry.directory {
            try control.check(); try validateVolumes()
            let parts = try SafetyPolicy.relativeComponents(entry.path)
            let from = try source.descend(parts)
            let to = try output.descend(parts)
            guard fcopyfile(from.fd, to.fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw HarborError.unsafe("Directory metadata copy failed. Output retained.")
            }
            try to.sync()
        }
        try control.check(); try validateVolumes()
        guard fcopyfile(source.fd, output.fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw HarborError.unsafe("Root folder metadata copy failed.")
        }
        try output.sync(); try destinationVolume.sync(); try validateVolumes(); try control.check()
    }

    private func hash(_ fd: Int32, control: WorkControl, rate: Int, validate: () throws -> Void) throws -> String {
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw HarborError.unsafe("Cannot seek file for verification.") }
        return try stream(fd, output: nil, control: control, rate: rate, validate: validate)
    }
    private func transfer(_ input: Int32, _ output: Int32, control: WorkControl, rate: Int, validate: () throws -> Void) throws -> String {
        return try stream(input, output: output, control: control, rate: rate, validate: validate)
    }
    private func stream(_ input: Int32, output: Int32?, control: WorkControl, rate: Int, validate: () throws -> Void) throws -> String {
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 512 * 1024)
        while true {
            try control.check(); try validate()
            let start = ProcessInfo.processInfo.systemUptime
            let count = read(input, &buffer, buffer.count)
            guard count >= 0 else { throw HarborError.unsafe("Read failed. Drive disconnected or I/O error.") }
            if count == 0 { break }
            digest.update(data: Data(buffer.prefix(count)))
            if let output {
                try buffer.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < count {
                        try control.check(); try validate()
                        let wrote = write(output, raw.baseAddress!.advanced(by: offset), count - offset)
                        guard wrote > 0 else { throw HarborError.unsafe("Write failed. Partial retained.") }
                        offset += wrote
                    }
                }
            }
            let wait = Double(count) / Double(rate) - (ProcessInfo.processInfo.systemUptime - start)
            if wait > 0 {
                let until = ProcessInfo.processInfo.systemUptime + wait
                while ProcessInfo.processInfo.systemUptime < until {
                    try control.check(); try validate()
                    Thread.sleep(forTimeInterval: min(0.05, until - ProcessInfo.processInfo.systemUptime))
                }
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
