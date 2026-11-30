import Foundation
import Darwin

struct CableReadResult: Equatable {
    let megabytesPerSecond: [Double]
    let bytesPerRound: Int
    var median: Double { megabytesPerSecond.sorted()[megabytesPerSecond.count / 2] }
}

enum CableReadTest {
    enum Failure: LocalizedError {
        case unsafeFile, tooSmall, changed, cancelled, readFailed(Int32), cacheBypassUnavailable

        var errorDescription: String? {
            switch self {
            case .unsafeFile: return "Choose a regular file on the selected mounted drive (no links or nested volumes)."
            case .tooSmall: return "Choose a file of at least 128 MB for the comparison."
            case .changed: return "The file or drive changed during the test. This run is invalid."
            case .cancelled: return "Test stopped. This run is invalid."
            case .readFailed(let code): return "Read failed (OS error \(code)). This run is invalid."
            case .cacheBypassUnavailable: return "macOS could not disable file caching for this test."
            }
        }
    }

    static func run(file: URL, mount: URL, bytesPerRound: Int = 128 * 1024 * 1024,
                    rounds: Int = 3, shouldStop: () -> Bool = { false },
                    progress: (Int, Double) -> Void = { _, _ in }) throws -> CableReadResult {
        precondition(bytesPerRound > 0 && rounds > 0)
        let root = mount.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { throw Failure.unsafeFile }
        var rootStat = stat()
        guard stat(root, &rootStat) == 0 else { throw Failure.unsafeFile }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsafeFile }
        defer { close(fd) }
        var initial = stat()
        guard fstat(fd, &initial) == 0, (initial.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              initial.st_dev == rootStat.st_dev else { throw Failure.unsafeFile }
        guard initial.st_size >= bytesPerRound else { throw Failure.tooSmall }
        guard fcntl(fd, F_NOCACHE, 1) == 0 else { throw Failure.cacheBypassUnavailable }

        let chunk = 512 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 4096)
        defer { buffer.deallocate() }
        var speeds: [Double] = []
        for round in 1...rounds {
            if shouldStop() { throw Failure.cancelled }
            var offset = 0
            let start = ProcessInfo.processInfo.systemUptime
            while offset < bytesPerRound {
                if shouldStop() { throw Failure.cancelled }
                let count = min(chunk, bytesPerRound - offset)
                let readCount = pread(fd, buffer, count, off_t(offset))
                guard readCount > 0 else { throw Failure.readFailed(readCount < 0 ? errno : EIO) }
                offset += readCount
            }
            var current = stat()
            guard fstat(fd, &current) == 0, current.st_dev == initial.st_dev,
                  current.st_ino == initial.st_ino, current.st_size == initial.st_size,
                  current.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
                  stat(root, &rootStat) == 0, rootStat.st_dev == initial.st_dev else {
                throw Failure.changed
            }
            let elapsed = max(ProcessInfo.processInfo.systemUptime - start, 0.001)
            let speed = Double(bytesPerRound) / 1_000_000 / elapsed
            speeds.append(speed)
            progress(round, speed)
        }
        return CableReadResult(megabytesPerSecond: speeds, bytesPerRound: bytesPerRound)
    }
}
