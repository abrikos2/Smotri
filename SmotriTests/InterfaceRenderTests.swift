import AppKit
import SwiftUI
import XCTest
@testable import Smotri

/// Deterministic offscreen views; no streaming providers, credentials or network needed.
final class InterfaceRenderTests: XCTestCase {
    @MainActor
    func testPlayerTrackAndNavigationRender() throws {
        for name in ["view-column","folder-text-outline","star","refresh","settings","account","skip-previous","skip-next","play","pause","playlist-play","fullscreen"] {
            XCTAssertNotNil(NSImage(named: NSImage.Name("mdi-" + name)), "Missing bundled icon: " + name)
        }

        let fixture = VStack(alignment: .leading, spacing: 20) {
            LibraryNavigationBar(page: .constant(.releases))
            Spacer()
            Text("Тестовый релиз").font(.system(size: 16, weight: .bold))
            HStack {
                Text("Серия 12").font(.system(size: 32, weight: .bold))
                Spacer()
                Text("8:24 / 24:00").font(.system(size: 13, weight: .bold))
            }
            LibrixTrack(value: .constant(504), maximum: 1440, color: SmotriTheme.accent, timeLabel: true) { _ in }
            HStack {
                LibrixIcon(name: "view-column")
                LibrixIcon(name: "star")
                LibrixIcon(name: "playlist-play")
                Spacer()
                LibrixIcon(name: "skip-previous")
                LibrixIcon(name: "play", size: 40).frame(width: 90, height: 90)
                LibrixIcon(name: "skip-next")
                Spacer()
                LibrixTrack(value: .constant(0.7), maximum: 1, color: .white, step: 0.1) { _ in }.frame(width: 70)
                Text("1x").font(.system(size: 12, weight: .bold))
                LibrixIcon(name: "fullscreen", size: 28)
            }
        }
        .padding(32)
        .foregroundStyle(.white)
        .frame(width: 1280, height: 720)
        .background(Color.black)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: fixture)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, 1280)
        XCTAssertEqual(image.size.height, 720)

        let attachment = XCTAttachment(image: image)
        attachment.name = "Native player controls and navigation - 1280x720"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
