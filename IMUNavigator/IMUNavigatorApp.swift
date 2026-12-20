import SwiftUI
import UIKit

@main
struct IMUNavigatorApp: App {
    @StateObject var engine = SensorFusionEngine()
    init() {
        let segments = UISegmentedControl.appearance()
        segments.selectedSegmentTintColor = UIColor(Color.raySelection)
        segments.setTitleTextAttributes([.foregroundColor:UIColor.white],for:.selected)
        segments.setTitleTextAttributes([.foregroundColor:UIColor(white:0.83,alpha:1)],for:.normal)
        #if DEBUG && targetEnvironment(simulator)
        if let locale = ProcessInfo.processInfo.environment["RAYSEC_LANGUAGE"] {
            let english = locale == "en"
            precondition(L("设置") == (english ? "Settings" : "设置"))
            precondition(L("原路返回") == (english ? "Retrace" : "原路返回"))
            precondition(L("北") == (english ? "N" : "北"))
        }
        if let inventory = ProcessInfo.processInfo.environment["RAYSEC_SYMBOLS"] {
            let symbols = inventory.split(separator:",").map(String.init)
            var missing = symbols.filter { UIImage(systemName:$0) == nil }
            if UIImage(named:"RaysecBrand") == nil { missing.append("RaysecBrand") }
            let report = missing.joined(separator:" ")
            try! report.write(to:URL.documentsDirectory.appendingPathComponent("symbol-audit.txt"),atomically:true,encoding:.utf8)
        }
        #endif
    }

    var body: some Scene { 
        WindowGroup { 
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--preview-activity") {
                ActivityGallery().preferredColorScheme(.dark)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-memory") {
                NavigationStack { DisplaySettings(engine:engine) }
                    .environmentObject(engine).preferredColorScheme(.dark)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-models") {
                NavigationStack { DebugPanelView(engine:engine,initialTab:1) }
                    .environmentObject(engine).preferredColorScheme(.dark)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-archive") {
                NavigationStack {
                    SessionDetailView(fileURL:URL.documentsDirectory.appendingPathComponent("IMUNavigator.json"),onDeleted:{})
                }.environmentObject(engine).preferredColorScheme(.dark)
            } else {
                MainView().environmentObject(engine).preferredColorScheme(.dark)
            }
            #else
            MainView().environmentObject(engine).preferredColorScheme(.dark)
            #endif
        } 
    }
}
