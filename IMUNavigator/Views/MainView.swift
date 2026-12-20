import SwiftUI

struct MainView: View {
    var body: some View {
        TabView {
            DashboardView()
                .tabItem { Label("导航", systemImage: "location.north.line.fill") }
            HistoryView()
                .tabItem { Label("轨迹", systemImage: "folder.fill") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }.tabBarMinimizeBehavior(.onScrollDown)
    }
}
