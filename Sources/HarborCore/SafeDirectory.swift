import Foundation
import Darwin

final class SafeDirectory {
    let fd: Int32
    let device: dev_t
    let inode: ino_t
    init(path: String) throws {
        fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw HarborError.unsafe("Cannot open directory safely: \(path)") }
        var info = stat()
        guard fstat(fd, &info) == 0 else { close(fd); throw HarborError.unsafe("Cannot identify directory.") }
        device = info.st_dev; inode = info.st_ino
    }
    init(parent: Int32, name: String, device: dev_t) throws {
        fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw HarborError.unsafe("Unsafe or missing directory: \(name)") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device else {
            close(fd); throw HarborError.unsafe("Nested volume or changed directory refused.")
        }
        self.device = device; inode = info.st_ino
    }
    deinit { close(fd) }
    func descend(_ parts: [String], create: Bool = false) throws -> SafeDirectory {
        var current = self
        for part in parts {
            if create, mkdirat(current.fd, part, 0o700) != 0, errno != EEXIST {
                throw HarborError.unsafe("Cannot create destination directory.")
            }
            current = try SafeDirectory(parent: current.fd, name: part, device: device)
        }
        return current
    }
    func checkPath(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_dev == device, info.st_ino == inode, info.st_mode & S_IFMT == S_IFDIR else {
            throw HarborError.unsafe("Volume mount changed or disappeared. Writes stopped.")
        }
    }
    func names() throws -> [String] {
        let duplicate = dup(fd)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else {
            if duplicate >= 0 { close(duplicate) }; throw HarborError.unsafe("Cannot enumerate directory.")
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw HarborError.unsafe("Directory read failed.") }; break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { result.append(name) }
            guard result.count <= 20_000 else { throw HarborError.unsafe("Use a smaller folder batch: maximum 20,000 entries.") }
        }
        return result.sorted()
    }
    func regularFile(_ name: String) throws -> Int32 {
        let result = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard result >= 0 else { throw HarborError.unsafe("Cannot open source file: \(name)") }
        var info = stat()
        guard fstat(result, &info) == 0, info.st_dev == device, info.st_mode & S_IFMT == S_IFREG else {
            close(result); throw HarborError.unsafe("Links, special files and nested mounts are refused.")
        }
        _ = fcntl(result, F_NOCACHE, 1)
        return result
    }
    func exists(_ name: String) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
    }
    func sync() throws {
        guard fsync(fd) == 0 else { throw HarborError.unsafe("Destination directory sync failed.") }
    }
}

struct FileStamp: Codable, Equatable {
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let modifiedNanos: Int64
    let changed: Int64
    let changedNanos: Int64
    let mode: UInt16
    init(_ info: stat) {
        inode = UInt64(info.st_ino); size = info.st_size
        modified = Int64(info.st_mtimespec.tv_sec); modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
        changed = Int64(info.st_ctimespec.tv_sec); changedNanos = Int64(info.st_ctimespec.tv_nsec)
        mode = info.st_mode
    }
}
struct ManifestEntry: Codable, Equatable {
    let path: String
    let directory: Bool
    let stamp: FileStamp
}

func snapshot(_ root: SafeDirectory, control: WorkControl, validate: () throws -> Void) throws -> [ManifestEntry] {
    var entries: [ManifestEntry] = []
    var pathBytes = 0
    func walk(_ folder: SafeDirectory, prefix: String, depth: Int) throws {
        guard depth < 128 else { throw HarborError.unsafe("Folder nesting limit reached.") }
        try control.check(); try validate()
        for name in try folder.names() {
            try control.check()
            var info = stat()
            guard fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw HarborError.unsafe("Source changed during listing.") }
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            guard info.st_dev == root.device, isDirectory || info.st_mode & S_IFMT == S_IFREG else {
                throw HarborError.unsafe("Source contains a link, special file or nested volume: \(name)")
            }
            let path = prefix.isEmpty ? name : prefix + "/" + name
            pathBytes += path.utf8.count
            guard path.utf8.count <= 4096, pathBytes <= 8 * 1024 * 1024 else {
                throw HarborError.unsafe("Path manifest limit reached. Use a smaller folder batch.")
            }
            entries.append(ManifestEntry(path: path, directory: isDirectory, stamp: FileStamp(info)))
            guard entries.count <= 20_000 else { throw HarborError.unsafe("Use a smaller batch: maximum 20,000 entries per job.") }
            if isDirectory { try walk(SafeDirectory(parent: folder.fd, name: name, device: root.device), prefix: path, depth: depth + 1) }
        }
    }
    try walk(root, prefix: "", depth: 0)
    return entries
}
