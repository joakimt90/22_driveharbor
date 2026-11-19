import Foundation
import HarborCore

/// MJ-042 / MJ-123: the queue/dispatch and trust-transition decision logic
/// extracted from HarborStore as a pure reducer — no AppKit, no DispatchQueues,
/// no DiskArbitration. HarborStore builds a Snapshot at each decision point and
/// applies the returned decision verbatim; HarborStoreQueueTests pins the semantics.
enum HarborQueueReducer {
    struct Snapshot: Equatable {
        var busy = false
        var diskOperation = false
        var queueRunning = false
        var ready = true
        var hasJobsNeedingReview = false
    }

    enum Gate: Equatable {
        case open
        case blocked(reason: String)
    }

    /// HarborStore.mount: refuse unless trusted, idle and not copying.
    static func mountGate(_ snapshot: Snapshot, trusted: Bool) -> Gate {
        guard trusted else {
            return .blocked(reason: "Confirm this drive first — every new connection needs a review.")
        }
        guard !snapshot.busy else {
            return .blocked(reason: "Waiting for the current copy to reach a checkpoint.")
        }
        guard !snapshot.diskOperation else {
            return .blocked(reason: "Another drive mount or eject is already in progress.")
        }
        return .open
    }

    /// HarborStore.eject: refuse unless trusted and no disk operation is in
    /// flight — this is the duplicate-click debounce, because an active eject
    /// keeps diskOperation set until the eject settles. A running copy is
    /// allowed; it routes to the park path below.
    static func ejectGate(_ snapshot: Snapshot, trusted: Bool) -> Gate {
        guard trusted else {
            return .blocked(reason: "Ejection stays locked until you confirm this drive for this connection.")
        }
        guard !snapshot.diskOperation else {
            return .blocked(reason: "Another drive mount or eject is already in progress.")
        }
        return .open
    }

    // MARK: - Trust transition diff

    struct DriveTrustRecord: Equatable {
        var id: String
        var name: String
        var token: UUID
        var identity: DriveIdentity
        var trusted: Bool
    }

    enum RevocationKind: Equatable {
        case reconnected
        case identityChanged
    }

    struct TrustDiffResult: Equatable {
        var revocations: [String: String] = [:]
        var kinds: [String: RevocationKind] = [:]
        var disappearedNotice: String? = nil
    }

    static func diffTrustTransitions(
        previous: [String: DriveTrustRecord],
        current: [DriveTrustRecord]
    ) -> TrustDiffResult {
        var result = TrustDiffResult()
        let currentIDs = Set(current.map(\.id))
        let disappeared = previous.values
            .filter { !currentIDs.contains($0.id) }
            .sorted { $0.id < $1.id }
        if let first = disappeared.first {
            result.disappearedNotice = "\(first.name) disconnected. Reconnecting needs a fresh confirmation."
        }
        for curr in current {
            guard let prev = previous[curr.id], prev.trusted && !curr.trusted else { continue }
            if prev.identity != curr.identity {
                result.kinds[curr.id] = .identityChanged
                result.revocations[curr.id] = "\(curr.name)’s identity changed since you confirmed it. Mount and eject stay locked until you review it. Nothing was written or deleted."
            } else {
                result.kinds[curr.id] = .reconnected
                result.revocations[curr.id] = "\(curr.name) needs a fresh confirmation. You confirmed this drive on a previous connection. Confirm it again to mount or eject. No copies or checkpoints changed."
            }
        }
        return result
    }

    /// HarborStore.startQueue: only a ready, idle store may start, and jobs
    /// needing review block with the store's exact notice text.
    static func startQueueGate(_ snapshot: Snapshot) -> Gate {
        guard snapshot.ready, !snapshot.busy, !snapshot.diskOperation else { return .blocked(reason: "") }
        guard !snapshot.hasJobsNeedingReview else {
            return .blocked(reason: "Review interrupted or failed jobs before starting the queue.")
        }
        return .open
    }

    /// Where an eject click goes while a copy is running: parked until the
    /// job settles (queue paused at a checkpoint), or performed immediately.
    enum EjectDispatch: Equatable {
        case parkDuringQueue
        case performNow
    }

    static func ejectDispatch(busy: Bool) -> EjectDispatch {
        busy ? .parkDuringQueue : .performNow
    }

    /// What happens after a queue job settles. A parked eject always wins
    /// (matching HarborStore's original tail), a successful job continues a
    /// running queue, anything else settles.
    enum JobSettlement: Equatable {
        case performParkedEject
        case continueQueue
        case settle
    }

    static func jobSettlement(succeeded: Bool, queueRunning: Bool, hasParkedEject: Bool) -> JobSettlement {
        if hasParkedEject { return .performParkedEject }
        if succeeded && queueRunning { return .continueQueue }
        return .settle
    }
}
