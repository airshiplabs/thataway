import Testing
@testable import WieldCore

/// A made-up control's children: each child's reads, by attribute.
private struct Children {
    var list: AttributeRead<[String]> = .value(["a", "b"])
    var reads: [String: [String: AttributeRead<String>]] = [:]

    func firstText(limit: Int = 6) -> AttributeRead<String> {
        ChildText.first(
            in: list, limit: limit, attributes: ["AXValue", "AXTitle", "AXDescription"],
            read: { child, attribute in reads[child]?[attribute] ?? .none }
        )
    }
}

/// A failed read of a child's text is not a control with no child text: the gate judges that
/// text as a label, so Wield cannot tell what the control does.
@Suite struct ChildTextTests {
    @Test func theFirstChildWithTextGivesIt() {
        var children = Children()
        children.reads = ["b": ["AXTitle": .value("Delete")]]
        #expect(children.firstText() == .value("Delete"))
    }

    @Test func aBlankValueGivesWayToTheTitle() {
        var children = Children()
        children.reads = ["a": ["AXValue": .value("  "), "AXTitle": .value("Next")]]
        #expect(children.firstText() == .value("Next"))
    }

    @Test func noChildTextIsNone() {
        #expect(Children().firstText() == .none)
    }

    @Test func noChildrenIsNone() {
        var children = Children()
        children.list = .none
        #expect(children.firstText() == .none)
    }

    @Test func aFailedChildrenReadFails() {
        var children = Children()
        children.list = .failed
        #expect(children.firstText() == .failed)
    }

    @Test func aFailedReadBeforeAnyTextFailsThoughALaterChildHasText() {
        var children = Children()
        children.reads = ["a": ["AXTitle": .failed], "b": ["AXTitle": .value("Next")]]
        #expect(children.firstText() == .failed)
    }

    @Test func aFailedReadAfterTheFirstTextIsNeverMade() {
        var children = Children()
        children.reads = ["a": ["AXValue": .value("Next"), "AXTitle": .failed]]
        #expect(children.firstText() == .value("Next"))
    }

    @Test func aChildPastTheLimitIsNotRead() {
        var children = Children()
        children.reads = ["b": ["AXTitle": .value("Delete")]]
        #expect(children.firstText(limit: 1) == .none)
    }
}
