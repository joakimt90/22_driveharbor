import Testing
import Foundation
@testable import DriveHarbor

/// First presentation-mapping coverage — pure functions only, fake values.
@Suite
struct DrivePresentationTests {
    // MARK: Used fraction

    @Test func nilCapacityYieldsNoFraction() {
        #expect(DrivePresentation.usedFraction(capacity: nil, free: 250_000_000_000) == nil)
    }

    @Test func zeroCapacityYieldsNoFraction() {
        #expect(DrivePresentation.usedFraction(capacity: 0, free: 100) == nil)
    }

    @Test func nilFreeYieldsNoFraction() {
        #expect(DrivePresentation.usedFraction(capacity: 1_000_000_000, free: nil) == nil)
    }

    @Test func normalFractionIsShareUsed() {
        #expect(DrivePresentation.usedFraction(capacity: 1_000, free: 250) == 0.75)
        #expect(DrivePresentation.usedFraction(capacity: 1_000, free: 1_000) == 0.0)
    }

    @Test func freeGreaterThanCapacityClampsToZero() {
        #expect(DrivePresentation.usedFraction(capacity: 100, free: 500) == 0.0)
    }

    @Test func exactlyAtThresholdIsNotWarning() {
        #expect(!DrivePresentation.exceedsCapacityWarning(0.9))
        #expect(!DrivePresentation.exceedsCapacityWarning(0.89))
    }

    @Test func justAboveThresholdIsWarning() {
        #expect(DrivePresentation.exceedsCapacityWarning(0.900_001))
        #expect(DrivePresentation.exceedsCapacityWarning(1.0))
    }

    // MARK: Capacity text

    @Test func capacityTextFallsBackWhenDataMissing() {
        #expect(DrivePresentation.capacityText(capacity: nil, free: nil) == "Capacity not available")
        #expect(DrivePresentation.capacityText(capacity: 0, free: 100) == "Capacity not available")
        #expect(DrivePresentation.capacityText(capacity: 1_000, free: nil) == "Capacity not available")
    }

    @Test func capacityTextUsesFreeOfWording() {
        let text = DrivePresentation.capacityText(capacity: 1_000_000_000_000, free: 680_000_000_000)
        #expect(text == "680 GB free of 1 TB")
    }

    // MARK: State chips

    @Test func trustChipTextSplitsStickyTrustFromMountState() {
        #expect(DrivePresentation.trustChipText(isPreview: true, mounted: true, enrolled: false, trusted: false) == "Mounted")
        #expect(DrivePresentation.trustChipText(isPreview: true, mounted: false, enrolled: true, trusted: true) == "Unmounted")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: true, enrolled: false, trusted: false) == "Unmanaged")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: false, enrolled: false, trusted: false) == "Unmanaged")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: true, enrolled: true, trusted: false) == "Needs review")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: false, enrolled: true, trusted: false) == "Needs review")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: true, enrolled: true, trusted: true) == "Confirmed")
        #expect(DrivePresentation.trustChipText(isPreview: false, mounted: false, enrolled: true, trusted: true) == "Confirmed")
    }

    @Test func untrustedActionHintAndTrustChipHelpTextArePinned() {
        #expect(DrivePresentation.trustChipHelpText == "Confirmed for this connection only — unplugging or reconnecting needs a new review.")
        #expect(DrivePresentation.untrustedActionHint(enrolled: false, trusted: false) == nil)
        #expect(DrivePresentation.untrustedActionHint(enrolled: true, trusted: false) == "Confirm this drive to mount or eject.")
        #expect(DrivePresentation.untrustedActionHint(enrolled: true, trusted: true) == nil)
    }

    @Test func everyKnownDriveStatusMapsToAChipKind() {
        let statuses = [
            "Unmanaged", "Needs review", "Confirmed", "Review drive", "Mounting…", "Ejecting…",
            "Safe to remove", "Eject failed", "Unmounted", "Mounted"
        ]
        for status in statuses {
            // The mapping must accept the full fixed vocabulary without crashing
            // or inventing a new kind; every return is one of the five kinds.
            let kind = DrivePresentation.chipKind(forStatus: status)
            #expect(["neutral", "info", "success", "warning", "danger"].contains(String(describing: kind)))
        }
    }

    @Test func driveStatusChipKindsAreDistinctAndMeaningful() {
        #expect(DrivePresentation.chipKind(forStatus: "Confirmed") == .success)
        #expect(DrivePresentation.chipKind(forStatus: "Mounted") == .success)
        #expect(DrivePresentation.chipKind(forStatus: "Safe to remove") == .success)
        #expect(DrivePresentation.chipKind(forStatus: "Needs review") == .warning)
        #expect(DrivePresentation.chipKind(forStatus: "Review drive") == .warning)
        #expect(DrivePresentation.chipKind(forStatus: "Eject failed") == .danger)
        #expect(DrivePresentation.chipKind(forStatus: "Mounting…") == .info)
        #expect(DrivePresentation.chipKind(forStatus: "Ejecting…") == .info)
        #expect(DrivePresentation.chipKind(forStatus: "Unmanaged") == .neutral)
        #expect(DrivePresentation.chipKind(forStatus: "Unmounted") == .neutral)
    }

    @Test func unknownStatusFallsBackToNeutral() {
        #expect(DrivePresentation.chipKind(forStatus: "Something else") == .neutral)
    }

    @Test func jobStateChipMapping() {
        #expect(DrivePresentation.chipKind(forJobState: "complete", needsReview: false) == .success)
        #expect(DrivePresentation.chipKind(forJobState: "copying", needsReview: false) == .info)
        #expect(DrivePresentation.chipKind(forJobState: "verifying", needsReview: false) == .info)
        #expect(DrivePresentation.chipKind(forJobState: "failed", needsReview: false) == .danger)
        #expect(DrivePresentation.chipKind(forJobState: "interrupted", needsReview: false) == .danger)
        #expect(DrivePresentation.chipKind(forJobState: "queued", needsReview: false) == .neutral)
        #expect(DrivePresentation.chipKind(forJobState: "paused", needsReview: false) == .neutral)
    }

    @Test func jobReviewFlagOverridesStateKind() {
        #expect(DrivePresentation.chipKind(forJobState: "complete", needsReview: true) == .warning)
        #expect(DrivePresentation.chipKind(forJobState: "paused", needsReview: true) == .warning)
    }

    // MARK: Accessibility text

    @Test func accessibilityTextRoundsToWholePercent() {
        #expect(DrivePresentation.usedAccessibilityText(used: 0.912) == "Drive 91% full")
        #expect(DrivePresentation.usedAccessibilityText(used: 0.896) == "Drive 90% full")
        #expect(DrivePresentation.usedAccessibilityText(used: 1.0) == "Drive 100% full")
        #expect(DrivePresentation.usedAccessibilityText(used: 0.0) == "Drive 0% full")
    }

    @Test func accessibilityTextReportsMissingUsage() {
        #expect(DrivePresentation.usedAccessibilityText(used: nil) == "Capacity usage not available")
    }

    // MARK: Solid-state badge

    @Test func solidStateBadgeOnlyShownWhenKnown() {
        #expect(DrivePresentation.solidStateBadge(true) == "SSD")
        #expect(DrivePresentation.solidStateBadge(false) == "Hard disk")
        #expect(DrivePresentation.solidStateBadge(nil) == nil)
    }

    // MARK: Filesystem & NTFS badges

    @Test func filesystemBadgeNormalizesKnownVolumeTypes() {
        #expect(DrivePresentation.filesystemBadge("msdos") == "FAT32")
        #expect(DrivePresentation.filesystemBadge("MS-DOS FAT32") == "FAT32")
        #expect(DrivePresentation.filesystemBadge("exfat") == "exFAT")
        #expect(DrivePresentation.filesystemBadge("apfs") == "APFS")
        #expect(DrivePresentation.filesystemBadge("hfs") == "HFS+")
        #expect(DrivePresentation.filesystemBadge("ufsd_NTFS") == "NTFS · Paragon")
        #expect(DrivePresentation.filesystemBadge("ntfs") == "NTFS")
        #expect(DrivePresentation.filesystemBadge(nil) == nil)
        #expect(DrivePresentation.filesystemBadge("   ") == nil)
    }

    @Test func cleanEjectCautionTargetsCrossPlatformVolumesOnly() {
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "msdos") != nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "exfat") != nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "ufsd_NTFS") != nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "ntfs") != nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "apfs") == nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: "hfs") == nil)
        #expect(DrivePresentation.cleanEjectCaution(filesystemType: nil) == nil)
    }
}
