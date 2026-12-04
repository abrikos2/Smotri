import SwiftUI
import AppKit

@MainActor
private final class SmotriAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ManagedXray.shared.synchronize()
    }
    func applicationWillTerminate(_ notification: Notification) {
        ManagedXray.shared.stop()
    }
}

@main struct SmotriApp: App {
    @NSApplicationDelegateAdaptor(SmotriAppDelegate.self) private var appDelegate
    init() {
        if let source = NSImage(named: "SmotriIcon") {
            let size = NSSize(width: 1024, height: 1024)
            let icon = NSImage(size: size, flipped: false) { rect in
                let tile = rect.insetBy(dx: 125, dy: 125)
                NSColor(calibratedWhite: 0.68, alpha: 1).setFill()
                NSBezierPath(roundedRect: tile, xRadius: 205, yRadius: 205).fill()
                let side = tile.width * 0.68
                let mark = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2,
                                  width: side, height: side)
                source.draw(in: mark)
                return true
            }
            NSApplication.shared.applicationIconImage = icon
        }
    }

    var body: some Scene {
        WindowGroup("Смотри") {
            ContentView()
        }
    }
}
