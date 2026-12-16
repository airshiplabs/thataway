import Testing
@testable import WieldCore

/// A made-up Accessibility tree: each node's reads, by name.
private struct Tree {
    var roles: [String: AttributeRead<String>] = [:]
    var parents: [String: AttributeRead<String>] = [:]
    var children: [String: AttributeRead<[String]>] = [:]
    var pages: [String: String] = [:]

    func place(of node: String, limit: Int = 10) -> StepTarget.Place {
        TargetPlace.place(
            of: node, limit: limit,
            role: { roles[$0] ?? .none }, parent: { parents[$0] ?? .none },
            children: { children[$0] ?? .none }, page: { pages[$0] }
        )
    }
}

private let page = "https://example.com/a"
private let inner = "https://frame.example/b"

/// A button in a group in a window: the plain native case.
private var native: Tree {
    var tree = Tree()
    tree.roles = ["button": .value("AXButton"), "group": .value("AXGroup"), "window": .value("AXWindow")]
    tree.parents = ["button": .value("group"), "group": .value("window")]
    return tree
}

/// A link in a page, and the page's scroll bar beside it in the scroll area that holds both.
private var webView: Tree {
    var tree = Tree()
    tree.roles = [
        "link": .value("AXLink"), "web": .value("AXWebArea"), "scrollArea": .value("AXScrollArea"),
        "scrollBar": .value("AXScrollBar"), "group": .value("AXGroup"), "window": .value("AXWindow"),
    ]
    tree.parents = [
        "link": .value("web"), "web": .value("scrollArea"), "scrollBar": .value("scrollArea"),
        "scrollArea": .value("group"), "group": .value("window"),
    ]
    tree.children = ["scrollArea": .value(["web", "scrollBar"])]
    tree.pages = ["web": page]
    return tree
}

struct TargetPlaceTests {
    @Test func anElementUnderAWindowWithNoWebAreaIsNative() {
        #expect(native.place(of: "button") == .native)
    }

    @Test func anElementInAWebAreaIsInThatPage() {
        #expect(webView.place(of: "link") == .web(page: page))
    }

    @Test func aPagesScrollBarIsInThatPage() {
        #expect(webView.place(of: "scrollBar") == .web(page: page))
    }

    @Test func aFramesScrollBarIsInTheFramesPageNotTheOuterPage() {
        var tree = webView
        tree.roles["frameScrollArea"] = .value("AXScrollArea")
        tree.roles["frameWeb"] = .value("AXWebArea")
        tree.roles["frameBar"] = .value("AXScrollBar")
        tree.parents["frameBar"] = .value("frameScrollArea")
        tree.parents["frameScrollArea"] = .value("web")
        tree.children["frameScrollArea"] = .value(["frameWeb", "frameBar"])
        tree.pages["frameWeb"] = inner
        #expect(tree.place(of: "frameBar") == .web(page: inner))
    }

    @Test func aNativeScrollAreaWithNoWebAreaIsWalkedPast() {
        var tree = native
        tree.roles["scrollArea"] = .value("AXScrollArea")
        tree.parents["group"] = .value("scrollArea")
        tree.parents["scrollArea"] = .value("window")
        tree.children["scrollArea"] = .value(["group"])
        #expect(tree.place(of: "button") == .native)
    }

    @Test func anElementWithNoRoleIsWalkedPast() {
        var tree = native
        tree.roles["group"] = AttributeRead.none
        #expect(tree.place(of: "button") == .native)
    }

    @Test func aScrollAreaWithNoChildrenIsWalkedPast() {
        var tree = native
        tree.roles["group"] = .value("AXScrollArea")
        tree.children["group"] = AttributeRead.none
        #expect(tree.place(of: "button") == .native)
    }

    @Test func aFailedRoleReadOnAWebAreaIsUnreadNotNative() {
        var tree = webView
        tree.roles["web"] = .failed
        #expect(tree.place(of: "link") == .unread)
    }

    @Test func aFailedRoleReadOnTheElementIsUnread() {
        var tree = native
        tree.roles["button"] = .failed
        #expect(tree.place(of: "button") == .unread)
    }

    @Test func aFailedChildrenReadOnAScrollAreaIsUnread() {
        var tree = webView
        tree.children["scrollArea"] = .failed
        #expect(tree.place(of: "scrollBar") == .unread)
    }

    @Test func aFailedRoleReadOnAScrollAreasChildIsUnread() {
        var tree = webView
        tree.roles["web"] = .failed
        #expect(tree.place(of: "scrollBar") == .unread)
    }

    @Test func aWebAreaBesideAChildWhoseRoleFailedStillNamesThePage() {
        var tree = webView
        tree.children["scrollArea"] = .value(["broken", "web", "scrollBar"])
        tree.roles["broken"] = .failed
        #expect(tree.place(of: "scrollBar") == .web(page: page))
    }

    @Test func aFailedParentReadIsUnread() {
        var tree = native
        tree.parents["group"] = .failed
        #expect(tree.place(of: "button") == .unread)
    }

    @Test func noParentBeforeAWindowIsUnread() {
        var tree = native
        tree.parents["group"] = AttributeRead.none
        #expect(tree.place(of: "button") == .unread)
    }

    @Test func aWalkThatReachesItsLimitIsUnread() {
        #expect(native.place(of: "button", limit: 1) == .unread)
        #expect(native.place(of: "button", limit: 2) == .native)
    }
}

/// A made-up screen after a typeAt's click: what the hit test at the point found, the text
/// field that holds each element, and each element's window.
private struct ClickedPoint {
    var hit: String? = "label"
    var fields: [String: String] = ["field": "field", "fieldText": "field"]
    var windows: [String: String] = ["label": "main", "field": "main", "fieldText": "main"]

    func holds(_ field: String) -> Bool {
        FieldAtPoint.holds(field, hit: hit, field: { fields[$0] }, window: { windows[$0] }, same: ==)
    }
}

/// After an approved typeAt at a point that is no text field, Wield types into the field that
/// has the keyboard only when a hit test at the point finds that field, or finds an element
/// in that field's window.
@Suite struct FieldAtPointTests {
    @Test func theHitTestFindingTheFieldOrTextInsideItHoldsIt() {
        var point = ClickedPoint()
        point.hit = "field"
        #expect(point.holds("field"))
        point.hit = "fieldText"
        #expect(point.holds("field"))
    }

    @Test func aHitInTheFieldsWindowHoldsIt() {
        #expect(ClickedPoint().holds("field"))
    }

    /// A label in a floating panel that never becomes key: the focused field in the main
    /// window under the panel gets no text.
    @Test func aHitInAnotherWindowDoesNotHoldIt() {
        var point = ClickedPoint()
        point.windows["label"] = "panel"
        #expect(!point.holds("field"))
    }

    @Test func aFailedHitTestDoesNotHoldIt() {
        var point = ClickedPoint()
        point.hit = nil
        #expect(!point.holds("field"))
    }

    @Test func aWindowThatCannotBeReadDoesNotHoldIt() {
        var point = ClickedPoint()
        point.windows["label"] = nil
        #expect(!point.holds("field"))
        point = ClickedPoint()
        point.windows["field"] = nil
        #expect(!point.holds("field"))
    }

    @Test func aHitOnAnotherFieldInTheSameWindowStillHoldsItByTheWindow() {
        var point = ClickedPoint()
        point.hit = "other"
        point.fields["other"] = "other"
        point.windows["other"] = "main"
        #expect(point.holds("field"))
        point.windows["other"] = nil
        #expect(!point.holds("field"))
    }
}
