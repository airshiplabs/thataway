/// Reads a step's target again after the pointer arrived, a few times, until a read equals
/// the first. A page can redraw under the pointer for a moment, so one read that differs is
/// not yet a change. A swap that lasts never matches, so the step never posts onto it.
public enum Reread {
    public enum Outcome<Read: Equatable>: Equatable {
        /// This read equals the first one. The step may post right after it.
        case matched(Read)
        /// No read equalled the first one. This is the last read.
        case changed(Read)
        /// A read that ends the step at once, such as a Wield window under the pointer.
        case stopped(Read)
        /// A cancel came before a read, or during the last read when it did not match. The
        /// user's own input cancels a run and can also change what the point shows, so that
        /// read is a pause, not a change.
        case cancelled
    }

    /// Reads up to `attempts` times, with `pause` between reads, and checks `isCancelled`
    /// before each read and after a last read that does not match. The closures run in the
    /// caller's isolation.
    public static func untilMatch<Read: Equatable>(
        isolation: isolated (any Actor)? = #isolation,
        attempts: Int,
        read: () async -> Read,
        matches: (Read) -> Bool,
        stops: (Read) -> Bool,
        isCancelled: () -> Bool,
        pause: () async -> Void
    ) async -> Outcome<Read> {
        var last: Read?
        for attempt in 0..<attempts {
            if attempt > 0 { await pause() }
            if isCancelled() { return .cancelled }
            let found = await read()
            if stops(found) { return .stopped(found) }
            if matches(found) { return .matched(found) }
            last = found
        }
        guard let last, !isCancelled() else { return .cancelled }
        return .changed(last)
    }
}
