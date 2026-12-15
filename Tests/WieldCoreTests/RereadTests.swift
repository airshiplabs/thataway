import Testing
@testable import WieldCore

/// A run of reads with a script of results, counting reads and pauses.
@MainActor
private final class Script {
    var results: [Int]
    var reads = 0
    var pauses = 0
    var cancelAfterReads: Int?

    init(_ results: [Int], cancelAfterReads: Int? = nil) {
        self.results = results
        self.cancelAfterReads = cancelAfterReads
    }

    func run(first: Int = 1, stopsOn stop: Int = -1) async -> Reread.Outcome<Int> {
        await Reread.untilMatch(
            attempts: 3,
            read: { self.reads += 1; return self.results[self.reads - 1] },
            matches: { $0 == first },
            stops: { $0 == stop },
            isCancelled: { self.cancelAfterReads.map { self.reads >= $0 } ?? false },
            pause: { self.pauses += 1 }
        )
    }
}

@MainActor
struct RereadTests {
    @Test func aFirstReadThatMatchesEndsAtOnce() async {
        let script = Script([1])
        #expect(await script.run() == .matched(1))
        #expect(script.reads == 1)
        #expect(script.pauses == 0)
    }

    @Test func aReadThatMatchesOnTheThirdTryMatches() async {
        let script = Script([2, 2, 1])
        #expect(await script.run() == .matched(1))
        #expect(script.reads == 3)
        #expect(script.pauses == 2)
    }

    @Test func threeReadsThatNeverMatchAreAChangeWithTheLastRead() async {
        let script = Script([2, 3, 4, 1])
        #expect(await script.run() == .changed(4))
        #expect(script.reads == 3)
    }

    @Test func aCancelBeforeTheNextReadEndsWithNoFurtherRead() async {
        let script = Script([2, 1], cancelAfterReads: 1)
        #expect(await script.run() == .cancelled)
        #expect(script.reads == 1)
    }

    @Test func aCancelBeforeTheFirstReadReadsNothing() async {
        let script = Script([1], cancelAfterReads: 0)
        #expect(await script.run() == .cancelled)
        #expect(script.reads == 0)
    }

    @Test func aReadThatStopsEndsAtOnce() async {
        let script = Script([2, 9, 1])
        #expect(await script.run(stopsOn: 9) == .stopped(9))
        #expect(script.reads == 2)
    }
}
