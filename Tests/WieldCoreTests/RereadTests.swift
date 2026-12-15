import CoreGraphics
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

/// A read after the pointer arrived against the read before it moved.
struct PointerArrivalTests {
    static let frame = CGRect(x: 100, y: 200, width: 120, height: 32)
    static func button(_ label: String = "Next", frame: CGRect? = frame, place: StepTarget.Place = .web(page: "https://two.wield.test/next"))
        -> StepTarget {
        StepTarget(appPID: 501, appName: "Mail", kind: .button, label: label, isSecure: false, takesText: false, frame: frame, place: place)
    }

    @Test func anEqualReadMatchesWhicheverElementItCameFrom() {
        #expect(Self.button().matchesAfterPointerArrived(Self.button(), sameElement: true))
        #expect(Self.button().matchesAfterPointerArrived(Self.button(), sameElement: false))
    }

    @Test func theSameElementWhoseHoverStyleMovedItsBoxMatches() {
        let grown = Self.frame.insetBy(dx: -2, dy: -1)
        #expect(Self.button().matchesAfterPointerArrived(Self.button(frame: grown), sameElement: true))
    }

    @Test func anotherElementWithEqualFieldsInAnotherBoxDoesNotMatch() {
        let moved = Self.frame.offsetBy(dx: 0, dy: 4)
        #expect(!Self.button().matchesAfterPointerArrived(Self.button(frame: moved), sameElement: false))
    }

    @Test func theSameElementWithAnyOtherFieldChangedDoesNotMatch() {
        let grown = Self.frame.insetBy(dx: -2, dy: -1)
        let first = Self.button()
        let changed: [StepTarget] = [
            Self.button("Delete", frame: grown),
            Self.button(frame: grown, place: .web(page: "https://one.wield.test/fields")),
            Self.button(frame: grown, place: .native),
            Self.button(frame: nil),
            StepTarget(appPID: 502, appName: "Mail", kind: .button, label: "Next", isSecure: false, takesText: false, frame: grown, place: first.place),
            StepTarget(appPID: 501, appName: "Mail", kind: .link, label: "Next", isSecure: false, takesText: false, frame: grown, place: first.place),
            StepTarget(appPID: 501, appName: "Mail", kind: .button, label: "Next", isSecure: true, takesText: false, frame: grown, place: first.place),
            StepTarget(appPID: 501, appName: "Mail", kind: .button, label: "Next", isSecure: false, takesText: true, frame: grown, place: first.place),
        ]
        for second in changed {
            #expect(!first.matchesAfterPointerArrived(second, sameElement: true), "\(second)")
        }
    }
}
