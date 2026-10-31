import Foundation
import Darwin

public final class StateFile {
    public let directory: URL
    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw HarborError.unsafe("State directory must be a real directory, not a link.")
        }
        guard chmod(directory.path, 0o700) == 0 else { throw HarborError.unsafe("Cannot protect app state directory.") }
    }
    public func load() throws -> HarborState {
        let path = directory.appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return HarborState() }
        var state = try JSONDecoder().decode(HarborState.self, from: Data(contentsOf: path))
        guard state.schema == 1 else { throw HarborError.unsafe("Unknown state version. Writes disabled.") }
        state.requireReviewAfterLaunch()
        return state
    }
    public func save(_ state: HarborState) throws {
        try durableJSON(state, to: directory.appendingPathComponent("state.json"))
    }
}

public func durableJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let data = try JSONEncoder().encode(value)
    try data.write(to: url, options: .atomic)
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw HarborError.unsafe("Cannot sync saved state.") }
    defer { close(fd) }
    guard fsync(fd) == 0 else { throw HarborError.unsafe("Cannot sync saved state.") }
    let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard parent >= 0 else { throw HarborError.unsafe("Cannot sync state directory.") }
    defer { close(parent) }
    guard fsync(parent) == 0 else { throw HarborError.unsafe("Cannot sync state directory.") }
}
