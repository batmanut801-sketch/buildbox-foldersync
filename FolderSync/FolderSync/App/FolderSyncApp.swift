import SwiftUI

@main
struct FolderSyncApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(app)
                .tint(AppTheme.accent)
        }
    }
}
