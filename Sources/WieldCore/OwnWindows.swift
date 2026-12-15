public enum OwnWindows {
    /// Why Wield runs no step on its own windows: the scope line, the parse error, and the
    /// gate's refusal all give it.
    public static let refusal = "Wield does not act on its own windows"

    /// Wield's own normal-layer windows (Settings) can be pointed at.
    /// Its chat panel and overlay sit above the normal layer and are skipped.
    public static func isPointable(ownerPID: Int32, ownPID: Int32, layer: Int) -> Bool {
        ownerPID != ownPID || layer == 0
    }
}
