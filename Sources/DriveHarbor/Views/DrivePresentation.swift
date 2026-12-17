import Foundation

/// Pure presentation mapping for the harbor panel — no SwiftUI types, fully
/// unit-testable. View layers turn `ChipKind` into colours and symbols in
/// HarborStyle.swift. Only real Drive/Job data may flow through here; nothing
/// invents measurements the app does not collect.
enum DrivePresentation {
    static let capacityWarningThreshold = 0.9

    // MARK: Capacity

    /// Fraction of capacity in use. Nil when capacity is unknown or zero, or
    /// the free figure is missing; clamped to 0...1 so a free value larger
    /// than capacity cannot overshoot the bar.
    static func usedFraction(capacity: Int64?, free: Int64?) -> Double? {
        guard let total = capacity, total > 0, let free = free else { return nil }
        return min(1, max(0, 1 - Double(free) / Double(total)))
    }

    /// Above the 90% warning threshold — exactly 0.9 stays calm.
    static func exceedsCapacityWarning(_ used: Double) -> Bool {
        used > capacityWarningThreshold
    }

    /// "`free` free of `capacity`", or the fixed unavailable wording.
    static func capacityText(capacity: Int64?, free: Int64?) -> String {
        guard let total = capacity, total > 0, let free = free else { return "Capacity not available" }
        return "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }

    /// VoiceOver description of how full a drive is, rounded to whole percent.
    static func usedAccessibilityText(used: Double?) -> String {
        guard let used else { return "Capacity usage not available" }
        let percent = Int((used * 100).rounded())
        return "Drive \(percent)% full"
    }

    /// Solid-state badge text; nil when the system cannot tell. No invention.
    static func solidStateBadge(_ solidState: Bool?) -> String? {
        solidState.map { $0 ? "SSD" : "Hard disk" }
    }

    /// Compact filesystem badge derived from DiskArbitration / diskutil metadata.
    static func filesystemBadge(_ rawType: String?) -> String? {
        guard let trimmed = rawType?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower == "ufsd_ntfs" || lower.contains("paragon") {
            return "NTFS · Paragon"
        }
        if lower.contains("ntfs") {
            return "NTFS"
        }
        if lower == "msdos" || lower.contains("fat32") || lower.contains("ms-dos") {
            return "FAT32"
        }
        if lower == "exfat" || lower.contains("exfat") {
            return "exFAT"
        }
        if lower == "apfs" || lower.contains("apfs") {
            return "APFS"
        }
        if lower == "hfs" || lower.contains("hfs") || lower.contains("mac os extended") {
            return "HFS+"
        }
        return trimmed.uppercased()
    }

    /// Non-journaled / cross-platform volumes deserve an explicit clean-eject reminder.
    static func cleanEjectCaution(filesystemType: String?) -> String? {
        guard let badge = filesystemBadge(filesystemType) else { return nil }
        switch badge {
        case "FAT32", "exFAT", "NTFS", "NTFS · Paragon":
            return "Cross-platform volume — always use Safe eject."
        default:
            return nil
        }
    }

    // MARK: State chips

    static let trustChipHelpText = "Confirmed for this connection only — unplugging or reconnecting needs a new review."

    enum ChipKind: Equatable {
        case neutral
        case info
        case success
        case warning
        case danger
    }

    /// Sticky safety/trust header chip text, decoupled from transient OS mount or eject motion.
    static func trustChipText(isPreview: Bool, mounted: Bool, enrolled: Bool, trusted: Bool) -> String {
        if isPreview { return mounted ? "Mounted" : "Unmounted" }
        if !enrolled { return "Unmanaged" }
        if !trusted { return "Needs review" }
        return "Confirmed"
    }

    /// Inline action hint shown when an enrolled drive has not been confirmed for the active connection.
    static func untrustedActionHint(enrolled: Bool, trusted: Bool) -> String? {
        (enrolled && !trusted) ? "Confirm this drive to mount or eject." : nil
    }

    /// The panel's fixed drive status vocabulary, unchanged from the existing
    /// state machine. Colour alone never carries the state — HarborStyle pairs
    /// each kind with a symbol and the text stays visible.
    static func chipKind(forStatus status: String) -> ChipKind {
        switch status {
        case "Confirmed", "Mounted", "Safe to remove": return .success
        case "Needs review", "Review drive": return .warning
        case "Eject failed": return .danger
        case "Mounting…", "Ejecting…": return .info
        case "Unmanaged", "Unmounted": return .neutral
        default: return .neutral
        }
    }

    /// Queue rows: needsReview always wins (it demands an action).
    static func chipKind(forJobState state: String, needsReview: Bool) -> ChipKind {
        if needsReview { return .warning }
        switch state {
        case "complete": return .success
        case "failed", "interrupted": return .danger
        case "copying", "verifying": return .info
        default: return .neutral
        }
    }
}
