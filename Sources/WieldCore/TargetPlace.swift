/// One Accessibility attribute read. `none` is a read that worked and found nothing: the
/// element does not have the attribute, or it holds no value. `failed` is a read that did
/// not work, such as a timeout, so Wield cannot tell what the attribute holds.
public enum AttributeRead<Value> {
    case value(Value)
    case none
    case failed

    /// The value changed by `transform`. A value that `transform` cannot convert is `none`,
    /// because the read itself worked.
    public func map<Other>(_ transform: (Value) -> Other?) -> AttributeRead<Other> {
        switch self {
        case let .value(value): transform(value).map { .value($0) } ?? .none
        case .none: .none
        case .failed: .failed
        }
    }
}

extension AttributeRead: Equatable where Value: Equatable {}

/// Where a step's target sits, from a walk up its Accessibility parents. The walk is generic
/// over the element type, so the tests run it on a made-up tree.
public enum TargetPlace {
    static let webAreaRole = "AXWebArea"
    static let scrollAreaRole = "AXScrollArea"
    static let windowRole = "AXWindow"
    static let applicationRole = "AXApplication"

    /// Walks up from `start` to its window and finds where it sits: in the page of its nearest
    /// web area, or outside any web area. A frame is a nested web area with its own address,
    /// so it is its own page.
    ///
    /// WebKit puts a page's scroll bars beside its `AXWebArea`, as children of the
    /// `AXScrollArea` that holds both, so a scroll bar's own parents reach no web area of its
    /// page: the main frame's reach none at all, and a frame's reach the page that holds the
    /// frame. So the nearest scroll area that holds a web area names the page.
    ///
    /// Any read that fails on the way, and a walk that finds no parent or takes more than
    /// `limit` parents before a window, gives `unread`: Wield read nothing that shows the
    /// target is outside a web page. A read that finds no role or no children is not a
    /// failure, and the walk goes on.
    public static func place<Node>(
        of start: Node,
        limit: Int,
        role: (Node) -> AttributeRead<String>,
        parent: (Node) -> AttributeRead<Node>,
        children: (Node) -> AttributeRead<[Node]>,
        page: (Node) -> String?
    ) -> StepTarget.Place {
        var current = start
        for _ in 0...limit {
            switch role(current) {
            case .failed:
                return .unread
            case .value(webAreaRole):
                return .web(page: page(current))
            case .value(scrollAreaRole):
                switch webArea(in: current, role: role, children: children) {
                case .failed: return .unread
                case let .value(webArea): return .web(page: page(webArea))
                case .none: break
                }
            case .value(windowRole), .value(applicationRole):
                return .native
            case .value, .none:
                break
            }
            guard case let .value(next) = parent(current) else { return .unread }
            current = next
        }
        return .unread
    }

    /// The scroll area's web area child. A web area found wins over a child whose role could
    /// not be read, because the read that worked names the page.
    private static func webArea<Node>(
        in scrollArea: Node,
        role: (Node) -> AttributeRead<String>,
        children: (Node) -> AttributeRead<[Node]>
    ) -> AttributeRead<Node> {
        switch children(scrollArea) {
        case .failed: return .failed
        case .none: return .none
        case let .value(nodes):
            var anyFailed = false
            for node in nodes {
                switch role(node) {
                case .value(webAreaRole): return .value(node)
                case .failed: anyFailed = true
                case .value, .none: break
                }
            }
            return anyFailed ? .failed : .none
        }
    }
}
