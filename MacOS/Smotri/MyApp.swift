import SwiftUI
import AppKit

@main struct SmotriApp: App {
    @NSApplicationDelegateAdaptor(EpisodeNotificationDelegate.self) private var notifications
    var body: some Scene {
        WindowGroup("Смотри") {
            // A hosted unit test must never run the real account sync or resume pending uploads.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                ContentView()
            } else {
                EmptyView()
            }
        }
    }
}
