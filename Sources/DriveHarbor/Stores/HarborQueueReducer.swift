import Foundation

/// MJ-042: the queue/dispatch decision logic extracted from HarborStore as a
/// pure reducer — no AppKit, no DispatchQueues, no DiskArbitration. HarborStore
/// builds a Snapshot at each decision point and applies the returned decision
/// verbatim; HarborStoreQueueTests pins the semantics. An empty blocked reason
/// means the original store refused silently (no notice text).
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
        guard trusted else { return .blocked(reason: "") }
        guard !snapshot.busy else { return .blocked(reason: "") }
        guard !snapshot.diskOperation else { return .blocked(reason: "") }
        return .open
    }

    /// HarborStore.eject: refuse unless trusted and no disk operation is in
    /// flight — this is the duplicate-click debounce, because an active eject
    /// keeps diskOperation set until the eject settles. A running copy is
    /// allowed; it routes to the park path below.
    static func ejectGate(_ snapshot: Snapshot, trusted: Bool) -> Gate {
        guard trusted else { return .blocked(reason: "") }
        guard !snapshot.diskOperation else { return .blocked(reason: "") }
        return .open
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
