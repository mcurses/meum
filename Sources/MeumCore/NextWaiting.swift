import Foundation

/// "Go to Next Waiting Session" (⌘J): the newest wait first, then back in time. Sessions waiting for the person come
/// before finished unread ones; within each, the one that started waiting (or finished) last comes first, and sidebar
/// order breaks ties. Pressed again on the tab it went to, it goes on to the next older one, wrapping around at the end.
public enum NextWaiting {
    public struct Entry: Equatable, Sendable {
        public var id: UUID
        public var waiting: Bool
        /// When it started waiting or finished; nil sorts as the oldest.
        public var since: TimeInterval?
        /// Its place in the sidebar.
        public var order: Int
        public init(id: UUID, waiting: Bool, since: TimeInterval?, order: Int) {
            self.id = id; self.waiting = waiting; self.since = since; self.order = order
        }

        /// Comes before `o` in the walk.
        func precedes(_ o: Entry) -> Bool {
            if waiting != o.waiting { return waiting }
            if (since ?? 0) != (o.since ?? 0) { return (since ?? 0) > (o.since ?? 0) }
            return order < o.order
        }
    }

    /// `entries`: the waiting and unread tabs. `current`: the tab shown now. `last`: the entry the previous ⌘J went to,
    /// as it was then; the walk goes on after it while `current` is that tab (reading an unread tab takes it out of
    /// `entries`, so its old place is needed). Otherwise the newest wait that isn't the current tab.
    public static func pick(entries: [Entry], current: UUID?, last: Entry?) -> UUID? {
        let sorted = entries.sorted { $0.precedes($1) }
        guard let first = sorted.first else { return nil }
        guard let current, let last, last.id == current else {
            return (sorted.first { $0.id != current } ?? first).id
        }
        let from = sorted.first { $0.id == current } ?? last
        return (sorted.first { from.precedes($0) && $0.id != current } ?? first).id
    }
}
