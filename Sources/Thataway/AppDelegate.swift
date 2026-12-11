import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()
        Log.app.notice("launched; accessibility granted: \(Permissions.accessibilityGranted, privacy: .public)")
        if !Permissions.accessibilityGranted {
            Permissions.promptForAccessibility()
        }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "cursorarrow.rays",
            accessibilityDescription: "Thataway"
        )
        let menu = NSMenu()
        menu.addItem(
            withTitle: "Quit Thataway",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.menu = menu
        statusItem = item
    }
}
