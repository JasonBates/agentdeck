/// Owned by Summariser, under its lock. One field per slot, one slot per card.
/// A finished field yields to pending replies before the next field starts.
struct CardScheduler<Job> {
    let adaptive: Bool
    private var order: [String] = []
    private var waiting: [String: Job] = [:]
    private var running: Set<String> = []
    private var retired: Set<String> = []

    init(adaptive: Bool) { self.adaptive = adaptive }

    func isRunning(_ pane: String) -> Bool { running.contains(pane) }
    func isCurrent(_ pane: String) -> Bool { running.contains(pane) && !retired.contains(pane) }
    func pending(_ pane: String) -> Job? { waiting[pane] }

    /// Polling refreshes the queued input without losing the card's place.
    mutating func offer(_ job: Job, for pane: String) {
        guard !running.contains(pane) else { return }
        if waiting.updateValue(job, forKey: pane) == nil { order.append(pane) }
    }

    mutating func cancelPending(_ pane: String) {
        if waiting.removeValue(forKey: pane) != nil { order.removeAll { $0 == pane } }
    }

    mutating func next(prioritizing preferred: (Job) -> Bool = { _ in false }) -> (String, Job)? {
        let demand = running.count + waiting.count
        let limit = !adaptive || demand < 2 ? 1 : (demand < 4 ? 2 : 4)
        // On the way down let existing requests finish, never cancel an inference
        // just to meet the lower limit.
        guard running.count < limit, !order.isEmpty else { return nil }
        let index = order.firstIndex { waiting[$0].map(preferred) == true } ?? 0
        let pane = order.remove(at: index)
        guard let job = waiting.removeValue(forKey: pane) else { return nil }
        running.insert(pane)
        return (pane, job)
    }

    mutating func finish(_ pane: String) {
        running.remove(pane)
        retired.remove(pane)
    }

    mutating func retain(_ panes: Set<String>) {
        order.removeAll { !panes.contains($0) }
        waiting = waiting.filter { panes.contains($0.key) }
        // An old request still consumes a slot until it returns, even if a new
        // session has since appeared under the same pane id.
        retired.formUnion(running.subtracting(panes))
    }
}
