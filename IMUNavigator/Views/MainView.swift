import SwiftUI

struct MainView: View {
    @Environment(\.scenePhase) private var phase
    @State private var selection = 0

    init() {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        _selection = State(initialValue: args.contains("--preview-settings") ? 2 : args.contains("--preview-history") ? 1 : 0)
        #endif
    }

    var body: some View {
        TabView(selection:$selection) {
            Tab("导航",systemImage:"location.north.line.fill",value:0) {
                DashboardView(isVisible:selection == 0 && phase == .active)
            }
            Tab("轨迹",systemImage:"point.topleft.down.to.point.bottomright.curvepath.fill",value:1) {
                HistoryView(onNavigate:{ selection = 0 })
            }
            Tab("设置",systemImage:"gearshape.fill",value:2) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.never)
        .tint(.mint)
    }
}
