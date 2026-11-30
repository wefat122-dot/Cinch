import SwiftUI

@main
struct CinchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            MainView()
                .frame(minWidth: 640, minHeight: 440)
        }
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
        }
    }
}
