import Testing
import Foundation
@testable import DriveHarbor

@Suite
struct BlockerInspectorTests {
    @Test func parsesReadWriteAndProtectedBlockersWithCorrectOrdering() {
        let sample = """
        p101
        cPreview
        f4
        ar
        n/Volumes/EHDD_BACKUP/photos/trip.jpg
        p202
        cmds_stores
        f7
        ar
        n/Volumes/EHDD_BACKUP/.Spotlight-V100
        p303
        cTextEdit
        f3
        ar
        n/Volumes/EHDD_BACKUP/notes.txt
        f5
        aw
        n/Volumes/EHDD_BACKUP/draft.md
        p404
        ccom.paragon-software.ntfsd
        f2
        ar
        n/Volumes/EHDD_BACKUP
        """

        let blockers = BlockerInspector.parseLsofOutput(sample, mountPath: "/Volumes/EHDD_BACKUP")
        #expect(blockers.count == 4)

        // Writers sort first and must never allow graceful quit.
        #expect(blockers[0].command == "TextEdit")
        #expect(blockers[0].access == .writing)
        #expect(!blockers[0].canGracefullyQuit)
        #expect(blockers[0].badgeText == "Writing")
        #expect(blockers[0].samplePaths == ["/notes.txt", "/draft.md"])

        // Non-writing user apps sort next and allow graceful quit.
        #expect(blockers[1].command == "Preview")
        #expect(blockers[1].access == .readOnly)
        #expect(blockers[1].canGracefullyQuit)
        #expect(blockers[1].badgeText == "User app")
        #expect(blockers[1].samplePaths == ["/photos/trip.jpg"])

        // Protected system and Paragon driver daemons never allow quit.
        let protected = blockers.dropFirst(2)
        #expect(protected.allSatisfy { $0.isProtectedSystemProcess && !$0.canGracefullyQuit && $0.badgeText == "System" })
    }

    @Test func readWriteUpdateModeCountsAsWriting() {
        let sample = """
        p555
        cPhotos
        f8
        au
        n/Volumes/EHDD_BACKUP/library.db
        """
        let blockers = BlockerInspector.parseLsofOutput(sample, mountPath: "/Volumes/EHDD_BACKUP")
        #expect(blockers.count == 1)
        #expect(blockers[0].access == .writing)
        #expect(!blockers[0].canGracefullyQuit)
    }

    @Test func driveHarborItselfIsProtected() {
        #expect(BlockerInspector.isProtected(pid: 999, command: "DriveHarbor"))
        #expect(BlockerInspector.isProtected(pid: 1, command: "launchd"))
        #expect(BlockerInspector.isProtected(pid: 500, command: "com.paragon-software.ntfsd"))
        #expect(!BlockerInspector.isProtected(pid: 501, command: "Preview"))
    }
}
