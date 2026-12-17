import Foundation

struct VolumeBlocker: Identifiable, Equatable, Sendable {
    enum AccessMode: Int, Comparable, Equatable, Sendable {
        case unknown = 0
        case readOnly = 1
        case writing = 2

        static func < (lhs: AccessMode, rhs: AccessMode) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    let pid: Int32
    let command: String
    let access: AccessMode
    let samplePaths: [String]
    let isProtectedSystemProcess: Bool

    var id: Int32 { pid }

    /// Graceful quit is only offered for non-protected user processes without active write handles.
    var canGracefullyQuit: Bool {
        !isProtectedSystemProcess && access != .writing
    }

    var badgeText: String {
        if access == .writing { return "Writing" }
        if isProtectedSystemProcess { return "System" }
        return "User app"
    }
}

enum BlockerInspector {
    /// Processes that Drive Harbor never attempts to quit, even gracefully.
    static let protectedCommands: Set<String> = [
        "kernel_task",
        "launchd",
        "mds",
        "mds_stores",
        "mdworker",
        "mdworker_shared",
        "fseventsd",
        "diskarbitrationd",
        "com.paragon-software.ntfsd",
        "ntfsd",
        "backupd",
        "backupd-helper",
        "DriveHarbor"
    ]

    static func isProtected(pid: Int32, command: String) -> Bool {
        if pid <= 1 { return true }
        if protectedCommands.contains(command) { return true }
        let lower = command.lowercased()
        if lower.hasPrefix("com.paragon-software") || lower.hasPrefix("mds") || lower.hasPrefix("mdworker") {
            return true
        }
        return false
    }

    /// Parses `lsof -Fpcfan +f -- <mount>` output into grouped, write-aware blockers.
    /// Writers are sorted first, then user apps, then protected system processes.
    static func parseLsofOutput(_ text: String, mountPath: String) -> [VolumeBlocker] {
        struct Builder {
            let pid: Int32
            var command: String = ""
            var access: VolumeBlocker.AccessMode = .unknown
            var paths: [String] = []
        }

        var byPID: [Int32: Builder] = [:]
        var currentPID: Int32?
        var currentAccess: VolumeBlocker.AccessMode = .unknown

        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let prefix = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())
            switch prefix {
            case "p":
                if let pid = Int32(value) {
                    currentPID = pid
                    currentAccess = .unknown
                    if byPID[pid] == nil {
                        byPID[pid] = Builder(pid: pid)
                    }
                } else {
                    currentPID = nil
                }
            case "c":
                if let pid = currentPID, !value.isEmpty {
                    byPID[pid]?.command = value
                }
            case "f":
                currentAccess = .unknown
            case "a":
                let mode = parseAccessMode(value)
                currentAccess = mode
                if let pid = currentPID, let existing = byPID[pid] {
                    if mode > existing.access {
                        byPID[pid]?.access = mode
                    }
                }
            case "n":
                if let pid = currentPID, !value.isEmpty {
                    let normalized = normalizePath(value, mountPath: mountPath)
                    if let existing = byPID[pid] {
                        if currentAccess > existing.access {
                            byPID[pid]?.access = currentAccess
                        }
                        if !normalized.isEmpty, existing.paths.count < 3, !existing.paths.contains(normalized) {
                            byPID[pid]?.paths.append(normalized)
                        }
                    }
                }
            default:
                continue
            }
        }

        let blockers = byPID.values.compactMap { b -> VolumeBlocker? in
            let name = b.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return VolumeBlocker(
                pid: b.pid,
                command: name,
                access: b.access,
                samplePaths: b.paths,
                isProtectedSystemProcess: isProtected(pid: b.pid, command: name)
            )
        }

        return blockers.sorted { lhs, rhs in
            if lhs.access != rhs.access {
                return lhs.access > rhs.access
            }
            if lhs.isProtectedSystemProcess != rhs.isProtectedSystemProcess {
                return !lhs.isProtectedSystemProcess
            }
            let cmp = lhs.command.localizedStandardCompare(rhs.command)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.pid < rhs.pid
        }
    }

    static func parseAccessMode(_ raw: String) -> VolumeBlocker.AccessMode {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("w") || lower.contains("u") {
            return .writing
        }
        if lower.contains("r") {
            return .readOnly
        }
        return .unknown
    }

    private static func normalizePath(_ rawPath: String, mountPath: String) -> String {
        let cleanMount = mountPath.hasSuffix("/") ? String(mountPath.dropLast()) : mountPath
        if rawPath == cleanMount { return "/" }
        if rawPath.hasPrefix(cleanMount + "/") {
            return String(rawPath.dropFirst(cleanMount.count))
        }
        return rawPath
    }
}
