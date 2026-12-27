import AppKit
import SwiftUI
import XCTest
@testable import Smotri

/// Deterministic offscreen views; no streaming providers, credentials or network needed.
final class InterfaceRenderTests: XCTestCase {
    @MainActor
    func testBookmarkTabsFitWindowWidths() throws {
        let items = (0..<105).map {
            BookmarkTitle(id: String($0), source: "AniLiberty", sourceID: String($0), title: "Тест",
                          poster: nil, category: .favorites, watchStatus: .planned)
        }
        for width in [650, 820, 1320] {
            let tabs = BookmarkTabs(items: items, filter: .constant(.category(.planned)))
                .frame(width: CGFloat(width)).environment(\.colorScheme, .dark)
            let image = try XCTUnwrap(ImageRenderer(content: tabs).nsImage)
            XCTAssertLessThanOrEqual(image.size.height, 94)
            XCTAssertGreaterThanOrEqual(image.size.height, 40)
        }
    }
    @MainActor
    func testProviderSheetsShareTheSameWidthAndRenderInDarkMode() throws {
        let forms: [AnyView] = [AnyView(AccountView(account: .shared)),
                                AnyView(AnimeGoNativeLoginSheet(account: .shared)),
                                AnyView(YummySettingsView(service: .shared))]
        for form in forms {
            let renderer = ImageRenderer(content: form.environment(\.colorScheme, .dark))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.nsImage)
            XCTAssertEqual(image.size.width, 472)
            XCTAssertGreaterThan(image.size.height, 175)
            XCTAssertLessThan(image.size.height, 570)
        }
    }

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
