import SwiftUI
import UIKit

@main
struct IMUNavigatorApp: App {
    @StateObject var engine = SensorFusionEngine()
    #if DEBUG && targetEnvironment(simulator)
    init() {
        if let inventory = ProcessInfo.processInfo.environment["RAYSEC_SYMBOLS"] {
            let symbols = inventory.split(separator:",").map(String.init)
            var missing = symbols.filter { UIImage(systemName:$0) == nil }
            if UIImage(named:"RaysecBrand") == nil { missing.append("RaysecBrand") }
            let report = missing.joined(separator:" ")
            try! report.write(to:URL.documentsDirectory.appendingPathComponent("symbol-audit.txt"),atomically:true,encoding:.utf8)
        }
    }
    #endif

    var body: some Scene { 
        WindowGroup { 
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--preview-activity") {
                ActivityGallery().preferredColorScheme(.dark)
            } else {
                MainView().environmentObject(engine).preferredColorScheme(.dark)
            }
            #else
            MainView().environmentObject(engine).preferredColorScheme(.dark)
            #endif
        } 
    }
}
