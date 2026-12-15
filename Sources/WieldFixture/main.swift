import AppKit

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class Canvas: NSView {
    static let colour = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        Self.colour.setFill()
        bounds.fill()
    }

    override func isAccessibilityElement() -> Bool { false }
}

/// macOS finds no element in a window beneath the wallpaper, so answer from the window's frame.
final class HeadlessApplication: NSApplication {
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        let window = MainActor.assumeIsolated { windows.first { $0.isVisible && $0.frame.contains(point) } }
        return window?.accessibilityHitTest(point)
    }
}

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let labelText = "Quarterly revenue rose 12 percent to 4.2 million dollars."
    static let labelColour = NSColor(srgbRed: 1, green: 0.9, blue: 0, alpha: 1)
    static let buttonTitle = "Fixture Button"
    static let paragraphs = [
        "The first paragraph is about apples. Apples keep well in a cool cellar through the winter.",
        "The second paragraph is about bridges. A suspension bridge hangs its deck from cables.",
    ]

    static let levelBeneathWallpaper = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)

    private let framesURL: URL
    private let headless: Bool
    private static let contentSize = CGSize(width: 640, height: 760)

    private let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: Fixture.contentSize),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    private let label = NSTextField(labelWithString: Fixture.labelText)
    private let button = NSButton(title: Fixture.buttonTitle, target: nil, action: nil)
    private let scroll = NSTextView.scrollableTextView()
    private let canvas = Canvas()
    private var timesResignedActive = 0

    init(framesURL: URL, headless: Bool) {
        self.framesURL = framesURL
        self.headless = headless
    }

    private var textView: NSTextView { scroll.documentView as! NSTextView }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = FlippedView(frame: CGRect(origin: .zero, size: Self.contentSize))
        label.frame = CGRect(x: 64, y: 64, width: 512, height: 44)
        label.drawsBackground = true
        label.backgroundColor = Self.labelColour
        label.textColor = .black
        button.frame = CGRect(x: 64, y: 124, width: 160, height: 32)
        scroll.frame = CGRect(x: 64, y: 172, width: 512, height: 120)
        textView.font = .systemFont(ofSize: 14)
        textView.string = Self.paragraphs.joined(separator: "\n")
        canvas.frame = CGRect(x: 64, y: 308, width: 512, height: 148)
        [label, button, scroll, canvas].forEach(content.addSubview)

        window.title = "Wield Fixture"
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = content
        window.delegate = self
        let screen = NSScreen.screens[0].visibleFrame
        window.setFrameTopLeftPoint(CGPoint(x: screen.minX + 80, y: screen.maxY - 40))
        if headless {
            window.level = Self.levelBeneathWallpaper
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        DispatchQueue.main.async { self.writeFrames() }
    }

    func windowDidMove(_ notification: Notification) {
        writeFrames()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        writeFrames()
    }

    func applicationDidResignActive(_ notification: Notification) {
        timesResignedActive += 1
        writeFrames()
    }

    private func writeFrames() {
        let frames: [String: Any] = [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "active": NSApp.isActive,
            "timesResignedActive": timesResignedActive,
            "window": json(topLeft(window.frame)),
            "label": element(screenFrame(of: label), text: Self.labelText),
            "button": element(screenFrame(of: button), text: Self.buttonTitle),
            "textView": element(screenFrame(of: scroll), text: Self.paragraphs.joined(separator: "\n")),
            "paragraph1": paragraph(0),
            "paragraph2": paragraph(1),
            "canvas": element(screenFrame(of: canvas), text: ""),
        ]
        do {
            try JSONSerialization.data(withJSONObject: frames, options: [.prettyPrinted, .sortedKeys])
                .write(to: framesURL, options: .atomic)
        } catch {
            fatalError("could not write \(framesURL.path): \(error.localizedDescription)")
        }
    }

    private func screenFrame(of view: NSView) -> CGRect {
        topLeft(window.convertToScreen(view.convert(view.bounds, to: nil)))
    }

    private func paragraph(_ index: Int) -> [String: Any] {
        let whole = (textView.string as NSString).range(of: Self.paragraphs[index])
        let firstWords = screenFrame(ofCharacters: NSRange(location: whole.location, length: 20))
        var paragraph = element(screenFrame(ofCharacters: whole), text: Self.paragraphs[index])
        paragraph["point"] = ["x": Double(firstWords.midX), "y": Double(firstWords.midY)]
        return paragraph
    }

    private func screenFrame(ofCharacters range: NSRange) -> CGRect {
        guard let layout = textView.layoutManager, let container = textView.textContainer else {
            fatalError("the fixture text view has no layout manager")
        }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = textView.textContainerOrigin
        let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: origin.x, dy: origin.y)
        return topLeft(window.convertToScreen(textView.convert(bounds, to: nil)))
    }

    private func topLeft(_ appKitRect: CGRect) -> CGRect {
        CGRect(
            x: appKitRect.minX,
            y: NSScreen.screens[0].frame.height - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    private func element(_ frame: CGRect, text: String) -> [String: Any] {
        ["frame": json(frame), "point": ["x": Double(frame.midX), "y": Double(frame.midY)], "text": text]
    }

    private func json(_ rect: CGRect) -> [String: Any] {
        ["x": Double(rect.minX), "y": Double(rect.minY), "width": Double(rect.width), "height": Double(rect.height)]
    }
}

func printPixelSamples(ofPNGAt path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let image = NSBitmapImageRep(data: data) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let inset = 4
    func sample(_ x: Int, _ y: Int) -> [Int] {
        guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Int(($0 * 255).rounded()) }
    }
    let right = image.pixelsWide - 1 - inset
    let bottom = image.pixelsHigh - 1 - inset
    let samples: [String: Any] = [
        "width": image.pixelsWide,
        "height": image.pixelsHigh,
        "center": sample(image.pixelsWide / 2, image.pixelsHigh / 2),
        "topLeft": sample(inset, inset),
        "topRight": sample(right, inset),
        "bottomLeft": sample(inset, bottom),
        "bottomRight": sample(right, bottom),
    ]
    let json = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
    print(String(decoding: json, as: UTF8.self))
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "pixel" where arguments.count == 2:
    do {
        try printPixelSamples(ofPNGAt: arguments[1])
    } catch {
        FileHandle.standardError.write(Data("error: \(arguments[1]): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
case let framesPath? where arguments.count == 1 || arguments.dropFirst() == ["--headless"]:
    let headless = arguments.count == 2
    let application = headless ? HeadlessApplication.shared : NSApplication.shared
    let fixture = Fixture(framesURL: URL(fileURLWithPath: framesPath), headless: headless)
    application.setActivationPolicy(headless ? .accessory : .regular)
    application.delegate = fixture
    application.run()
default:
    FileHandle.standardError.write(Data("""
        usage: WieldFixture <frames.json> [--headless]
                                              show the fixture window and write its element frames;
                                              --headless keeps it beneath the wallpaper
               WieldFixture pixel <file.png>  print the size and sample colours of a PNG

        """.utf8))
    exit(2)
}
