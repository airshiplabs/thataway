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

    /// The user's own input both cancels the run and can change what the last read finds, so
    /// that read is a cancel, which pauses the task, and not a change, which fails the step.
    @Test func aCancelDuringTheLastReadThatDoesNotMatchIsACancel() async {
        let script = Script([2, 3, 4], cancelAfterReads: 3)
        #expect(await script.run() == .cancelled)
        #expect(script.reads == 3)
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

    /// A read of the same element with one field other than the frame changed, named for that field.
    struct ChangedRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let second: StepTarget
    }

    static let grown = frame.insetBy(dx: -2, dy: -1)
    static let changedRows: [ChangedRow] = [
        ChangedRow(testDescription: "label", second: button("Delete", frame: grown)),
        ChangedRow(testDescription: "page", second: button(frame: grown, place: .web(page: "https://one.wield.test/fields"))),
        ChangedRow(testDescription: "place", second: button(frame: grown, place: .native)),
        ChangedRow(testDescription: "frame read", second: button(frame: nil)),
        ChangedRow(
            testDescription: "app",
            second: StepTarget(appPID: 502, appName: "Mail", kind: .button, label: "Next", isSecure: false, takesText: false, frame: grown,
                               place: .web(page: "https://two.wield.test/next"))
        ),
        ChangedRow(
            testDescription: "kind",
            second: StepTarget(appPID: 501, appName: "Mail", kind: .link, label: "Next", isSecure: false, takesText: false, frame: grown,
                               place: .web(page: "https://two.wield.test/next"))
        ),
        ChangedRow(
            testDescription: "secure",
            second: StepTarget(appPID: 501, appName: "Mail", kind: .button, label: "Next", isSecure: true, takesText: false, frame: grown,
                               place: .web(page: "https://two.wield.test/next"))
        ),
        ChangedRow(
            testDescription: "takes text",
            second: StepTarget(appPID: 501, appName: "Mail", kind: .button, label: "Next", isSecure: false, takesText: true, frame: grown,
                               place: .web(page: "https://two.wield.test/next"))
        ),
    ]

    @Test(arguments: changedRows)
    func theSameElementWithAnyOtherFieldChangedDoesNotMatch(_ row: ChangedRow) {
        #expect(!Self.button().matchesAfterPointerArrived(row.second, sameElement: true))
    }
}

/// A press that falls back to a click reads the control's centre as a click reads its point.
/// The click posts only where that read shows the scanned control as the gate judged it.
struct PressFallbackTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let found: StepTarget?
        let sameControl: Bool
        let pointerAt: CGPoint?
        let why: String?
    }

    static let frame = PointerArrivalTests.frame
    static let centre = CGPoint(x: frame.midX, y: frame.midY)
    static let gated = PointerArrivalTests.button("Item 5")

    static let rows: [Row] = [
        Row(testDescription: "the scanned control, read as the gate saw it, shows the control",
            found: gated, sameControl: true, pointerAt: nil, why: nil),
        Row(testDescription: "another control at the centre, such as a nested Delete button, does not, even with equal fields",
            found: gated, sameControl: false, pointerAt: nil, why: "control"),
        Row(testDescription: "the scanned control with another label does not",
            found: PointerArrivalTests.button("Delete"), sameControl: true, pointerAt: nil, why: "fields"),
        Row(testDescription: "no target read at the centre does not",
            found: nil, sameControl: true, pointerAt: nil, why: "fields"),
        Row(testDescription: "before the pointer moves, a control that moved since the gate still shows the control",
            found: PointerArrivalTests.button("Item 5", frame: frame.offsetBy(dx: 0, dy: 40)), sameControl: true, pointerAt: nil, why: nil),
        Row(testDescription: "with the pointer there, a hover style that grows the box around the same centre shows the control",
            found: PointerArrivalTests.button("Item 5", frame: frame.insetBy(dx: -2, dy: -1)), sameControl: true, pointerAt: centre,
            why: nil),
        Row(testDescription: "with the pointer there, a box whose centre moved does not",
            found: PointerArrivalTests.button("Item 5", frame: frame.offsetBy(dx: 0, dy: 4)), sameControl: true, pointerAt: centre,
            why: "centre"),
    ]

    @Test(arguments: rows)
    func aFallbackClickPostsOnlyWhereTheReadShowsTheScannedControl(_ row: Row) {
        #expect(Self.gated.pressMismatch(row.found, sameControl: row.sameControl, pointerAt: row.pointerAt) == row.why)
    }
}
