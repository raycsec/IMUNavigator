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
        SimulatorPreviewAudit.note("app-init")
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
            Group {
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
            }
            .background {
                if SimulatorPreviewAudit.shared != nil {
                    SimulatorPreviewWindow().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            #else
            MainView().environmentObject(engine).preferredColorScheme(.dark)
            #endif
        } 
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Smoke-test evidence only; no entitlement, capture session, file outside the sandbox,
/// coordinates or scene contents. A launch receipt cannot stand in for a GPU completion.
nonisolated final class SimulatorPreviewAudit: @unchecked Sendable {
    static let shared: SimulatorPreviewAudit? = {
        let p = ProcessInfo.processInfo
        guard let nonce = p.environment["RAYSEC_PREVIEW_NONCE"], UUID(uuidString:nonce) != nil,
              let scene = p.environment["RAYSEC_PREVIEW_SCENE"],
              p.arguments.contains("--preview-" + scene) else { return nil }
        return SimulatorPreviewAudit(nonce:nonce,scene:scene,pid:p.processIdentifier)
    }()
    private let prefix: String
    private let lock = NSLock()
    private var stages: [String] = []
    private init(nonce:String,scene:String,pid:Int32) {
        prefix = [nonce,String(pid),scene].joined(separator:"|")
    }
    static func note(_ event:String) {
        guard let audit = shared else {return}
        audit.lock.withLock {
            guard audit.stages.count < 40, !audit.stages.contains(event) else {return}
            audit.stages.append(event)
            let content = ([audit.prefix]+audit.stages).joined(separator:"\n") + "\n"
            try? content.write(to:URL.documentsDirectory.appendingPathComponent("preview-audit.log"),
                               atomically:true,encoding:.utf8)
        }
    }
}

private struct SimulatorPreviewWindow: UIViewRepresentable {
    func makeUIView(context:Context) -> ProbeView { ProbeView() }
    func updateUIView(_ view:ProbeView,context:Context) {}
    static func dismantleUIView(_ view:ProbeView,coordinator:()) {view.stop()}
    final class ProbeView: UIView {
        private var link:CADisplayLink?
        private var consecutive = 0
        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else {return}
            SimulatorPreviewAudit.note("root-attached")
            let ticks = CADisplayLink(target:self,selector:#selector(tick))
            ticks.preferredFramesPerSecond = 10
            link = ticks
            ticks.add(to:.main,forMode:.common)
        }
        @objc private func tick() {
            guard let window,window.isKeyWindow,window.windowScene?.activationState == .foregroundActive,
                  !window.isHidden,window.bounds.width > 0,window.bounds.height > 0 else {
                consecutive = 0
                return
            }
            consecutive += 1
            if consecutive >= 2 { SimulatorPreviewAudit.note("foreground-window");stop() }
        }
        func stop() {link?.invalidate();link=nil;consecutive=0}
    }
}
#endif
