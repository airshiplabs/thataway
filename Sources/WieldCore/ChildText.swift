/// The text of a control's first child that has some, which the gate judges as one of the
/// control's labels. The walk is generic over the element type, so the tests run it on a
/// made-up control.
public enum ChildText {
    /// Reads each of the first `limit` children's `attributes` in order and gives the first
    /// text that is not blank. A failed read before that text is `failed`, as is a failed read
    /// of `children`: a later child's text would then stand in for a label Wield could not
    /// read. No children, or none with text, is `none`.
    public static func first<Node>(
        in children: AttributeRead<[Node]>,
        limit: Int,
        attributes: [String],
        read: (Node, String) -> AttributeRead<String>
    ) -> AttributeRead<String> {
        let nodes: [Node]
        switch children {
        case .failed: return .failed
        case .none: return .none
        case let .value(found): nodes = found
        }
        for child in nodes.prefix(limit) {
            for attribute in attributes {
                switch read(child, attribute) {
                case .failed:
                    return .failed
                case let .value(text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    return .value(text)
                case .value, .none:
                    break
                }
            }
        }
        return .none
    }
}
