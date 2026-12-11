public enum OwnWindows {
    /// Thataway's own normal-layer windows (Settings) can be pointed at.
    /// Its chat panel and overlay sit above the normal layer and are skipped.
    public static func isPointable(ownerPID: Int32, ownPID: Int32, layer: Int) -> Bool {
        ownerPID != ownPID || layer == 0
    }
}
