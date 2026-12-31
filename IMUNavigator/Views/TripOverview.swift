import SwiftUI

/// An ordinary in-app view, not system PiP. It reads only stored application state;
/// it never starts a camera, a location session, ARKit, or background work.
struct TripOverviewHost: View {
    @EnvironmentObject private var engine:SensorFusionEngine
    @Environment(\.scenePhase) private var phase
    @AppStorage("tripOverviewVisible") private var visible = false
    @AppStorage("tripOverviewCloud") private var withCloud = true
    @State private var frame: OverviewFrame?
    @State private var collapsed = false

    private struct OverviewFrame {
        let path:[Vector]
        let memory:CloudSnapshot?
        let stamp:Date?
        let cameraFeed:NavigationReadout.CameraFeed
        let recording:Bool
        let riding:Bool
    }

    var body: some View {
        if visible {
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:4) {
                    Button { collapsed.toggle() } label: {
                        Label("行程小窗",systemImage:collapsed ? "chevron.down" : "chevron.up")
                            .font(.caption.weight(.semibold)).lineLimit(1)
                    }.accessibilityIdentifier("trip.overview.collapse")
                    Spacer(minLength:0)
                    Button { visible = false } label: {
                        Image(systemName:"xmark").frame(width:32,height:32)
                    }.accessibilityLabel("关闭行程小窗").accessibilityIdentifier("trip.overview.close")
                }
                if !collapsed {
                    if let frame,!frame.path.isEmpty || frame.memory != nil {
                        SpatialScene(path:frame.path,hud:false,inset:true,
                                     memory:withCloud && !frame.riding ? frame.memory : nil)
                            .frame(height:90)
                        Text(verbatim:summary(frame)).font(.caption2).lineLimit(2)
                            .accessibilityIdentifier("trip.overview.status")
                    } else {
                        Label("等待行程记录",systemImage:"clock").font(.caption)
                            .accessibilityIdentifier("trip.overview.waiting")
                    }
                    Toggle(isOn:$withCloud) { Text("显示已记录点云").font(.caption2) }
                        .controlSize(.mini).accessibilityIdentifier("trip.overview.cloud")
                }
            }
            .padding(.horizontal,8).padding(.bottom,6)
            .frame(width:169)
            .background(.regularMaterial,in:.rect(cornerRadius:16))
            .overlay { RoundedRectangle(cornerRadius:16).stroke(.secondary.opacity(0.3),lineWidth:1) }
            .task(id:phase == .active && !collapsed) {
                guard phase == .active,!collapsed else { return }
                while !Task.isCancelled {
                    let riding = engine.transit || engine.motionStateStr == "Transit"
                    frame = OverviewFrame(path:engine.trace,memory:riding || !withCloud ? nil : engine.sceneDisplaySnapshot,
                                          stamp:engine.lastPresentationSampleDate,cameraFeed:engine.cameraFeedPresentation,recording:engine.isRecording,riding:riding)
                    do { try await Task.sleep(for:.seconds(1)) } catch { return }
                }
            }
            .onDisappear { frame = nil }
        }
    }
    private func summary(_ frame:OverviewFrame) -> String {
        let age = frame.stamp.map { Date().timeIntervalSince($0) }
        let foreground = phase == .active && frame.recording && (age.map { (0.0..<18.0).contains($0) } ?? false)
        let status = foreground ? L("应用内记录") : L("最近快照")
        let cloud = !withCloud ? L("仅路线") : frame.riding ? L("无车内配准点云") :
            frame.memory.map { LF("已记录 %lld 点",Int64($0.points.count)) } ?? L("暂无已记录点云")
        let cameraNote = (frame.cameraFeed == .interrupted || frame.cameraFeed == .paused) ? " · "+L(frame.cameraFeed.titleKey) : ""
        return status+" · "+(frame.stamp?.formatted(date:.omitted,time:.standard) ?? L("观测时间未知"))+" · "+cloud+cameraNote
    }
}
