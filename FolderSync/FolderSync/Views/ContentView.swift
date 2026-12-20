import SwiftUI

enum AppTab: Hashable {
    case sync
    case log
    case settings
}

struct ContentView: View {
    @EnvironmentObject private var app: AppState
    @State private var selectedTab: AppTab = .sync

    var body: some View {
        TabView(selection: $selectedTab) {
            SyncView(selectedTab: $selectedTab)
                .tabItem {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .tag(AppTab.sync)

            LogView()
                .tabItem {
                    Label("Log", systemImage: "list.bullet.rectangle")
                }
                .tag(AppTab.log)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .task {
            await app.bootstrap()
        }
    }
}
