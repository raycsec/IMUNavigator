import SwiftUI
import UIKit
import simd

struct DashboardView: View {
    @EnvironmentObject private var engine: SensorFusionEngine
    var isVisible = true

    var body: some View {
        NavigationWorkspace(engine:engine,visible:isVisible,recording:engine.isRecording,
                            camera:engine.cameraActive,canMap:engine.presentation.hasMap || engine.presentation.hasPath,
                            vehicle:engine.transit || engine.presentation.riding,hasPath:engine.presentation.hasPath)
            .equatable()
    }
}

private enum Display: Int, Hashable {
    case camera, orbit, plane, map
    var title: String {
        switch self { case .camera: L("相机融合"); case .orbit: L("三维轨迹")
                      case .plane: L("平面轨迹"); case .map: L("地理轨迹") }
    }
    var image: UIImage? {
        switch self {
        case .camera: UIImage(systemName:"camera")
        case .orbit: UIImage(systemName:"cube")
        case .plane: UIImage(systemName:"square.grid.2x2")
        case .map: UIImage(systemName:"map")
        }
    }
    static var initial: Self {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--preview-2d") || args.contains("--preview-return") { return .plane }
        if args.contains("--preview-route") && !args.contains("--preview-depth") { return .orbit }
        #endif
        return .camera
    }
}

private enum WorkspaceSheet: Int, Identifiable {
    case controls, details, calibration
    var id: Self { self }
    static var initial: Self? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--preview-controls") { return .controls }
        #endif
        return nil
    }
}

private struct NavigationWorkspace: View, Equatable {
    let engine: SensorFusionEngine
    let visible: Bool
    let recording: Bool
    let camera: Bool
    let canMap: Bool
    let vehicle: Bool
    let hasPath: Bool
    @State private var display = Display.initial
    @State private var sheet = WorkspaceSheet.initial
    @State private var expandDepth = false
    @State private var sensorAlert = false
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("recordGNSS") private var gps = true
    @AppStorage("showDepthInset") private var showDepth = true
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var phase
    @AppStorage("tripAutoSystemPiP") private var autoPiP = true
    private var retainMediaStage: Bool { autoPiP && visible && recording && sheet == nil && (display == .orbit || display == .camera) && phase != .active }
    private var displayActive: Bool { visible && phase == .active && sheet == nil }
    // An inactive foreground scene (for example a permission sheet or a
    // foreground transition) must not replace all camera controls with a
    // Spacer. Keep their layout alive; CameraPixels/DepthScene separately
    // suspend actual camera capture when inactive. Only retain an existing full-sized
    // media source across a possible system PiP transition, not a parallel visible HUD.
    private var stagePresented: Bool {
        displayActive || retainMediaStage || (visible && phase == .inactive && display == .camera &&
            (camera || previewDepth) && sheet == nil)
    }
    private var showMap: Bool { (canMap || recording) && gps }
    private var previewDepth: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--preview-depth")
        #else
        return false
        #endif
    }

    static func == (a: Self,b: Self) -> Bool {
        a.engine === b.engine && a.visible == b.visible && a.recording == b.recording &&
        a.camera == b.camera && a.canMap == b.canMap && a.vehicle == b.vehicle && a.hasPath == b.hasPath
    }

    var body: some View {
        ZStack {
            Color.rayBackground.ignoresSafeArea()
            if visible {
                if !recording && !hasPath {
                    DepartureView(engine:engine,map:engine.localization,display:$display,
                                  controls:{ sheet = .controls },details:{ sheet = .details },
                                  start:begin,calibrate:{ sheet = .calibration })
                } else if vertical == .compact {
                    HStack(spacing:16) {
                        if stagePresented { stage } else { Spacer() }
                        VStack(spacing:8) {
                            ScrollView {
                                VStack(spacing:8) { header; readings; guidance }
                            }.scrollBounceBehavior(.basedOnSize)
                            actions
                        }.frame(width:310)
                    }.padding(.vertical,5).padding(.horizontal,12)
                } else {
                    VStack(spacing:12) {
                        header
                        readings
                        if stagePresented { stage } else { Spacer() }
                        guidance
                        actions
                    }.padding(.horizontal,16).padding(.top,6).padding(.bottom,12)
                }
            }
        }
        .accessibilityElement(children:.contain)
        .foregroundStyle(.white).tint(Color.rayAccent)
        .onChange(of:displayActive,initial:true) { _,active in
            engine.displayDashboard(active)
        }
        .onDisappear { engine.displayDashboard(false) }
        .onChange(of:showMap) { _,ok in if !ok && display == .map { display = .plane } }
        .onChange(of:camera) { _,on in
            if !on { expandDepth = false }
        }
        .onChange(of:visible && recording,initial:true) { _,active in
            if active && engine.manualReturn && display == .camera && !camera { display = .plane }
        }
        .onChange(of:display) { _,_ in expandDepth = false }
        .onChange(of:mode) { _,next in
            if next == .pureIMU && display == .camera { display = .orbit }
        }
        .sheet(item:$sheet) { target in
            switch target {
            case .controls:
                NavigationControls(engine:engine)
                    .presentationDetents([.large]).presentationDragIndicator(.visible)
            case .details:
                NavigationStack {
                    DebugPanelView(engine:engine,initialTab:hasPath ? 3 : 0)
                        .toolbar {
                            ToolbarItem(placement:.confirmationAction) { Button("完成") { sheet = nil } }
                        }
                }.presentationDetents([.large])
            case .calibration:
                CalibrationView(onCalibrationDone:{ engine.startRecording() }).environmentObject(engine)
            }
        }
        .alert("无法开始记录",isPresented:$sensorAlert) {
            Button("知道了",role:.cancel) {}
        } message: { Text("当前设备无法提供运动数据，记录尚未开始。") }
    }

    private var header: some View {
        HStack(spacing:9) {
            Button { sheet = .controls } label: {
                SignalStatus(engine:engine)
            }.buttonStyle(.plain).accessibilityLabel("导航设置").accessibilityIdentifier("navigation.controls")
                .modifier(TripInsetDiagnosticReceipt())
            Spacer(minLength:0)
            if recording && hasPath && !vehicle {
                ReturnControl(engine:engine,map:engine.localization)
            }
            Button { sheet = .details } label: {
                Image(systemName:"waveform.path").frame(width:24,height:32)
            }.raySecondary().accessibilityLabel("传感器、模型与曲线")
            RouteMenu(engine:engine,map:engine.localization,recording:recording,camera:camera,vehicle:vehicle,
                      hasPath:hasPath,display:$display)
        }
    }

    private var readings: some View {
        VStack(alignment:.leading,spacing:3) {
            Button { sheet = .details } label: { Readings(engine:engine) }
                .buttonStyle(.plain).accessibilityElement(children:.combine)
                .accessibilityHint("轻点查看完整数据").accessibilityIdentifier("navigation.readings")
            if recording && mode == .pureIMU {
                TimelineView(.periodic(from:.now,by:1)) { _ in
                    let c = engine.cameraFreeCalibrationStatus(at:ProcessInfo.processInfo.systemUptime)
                    let key: String = switch c.phase {
                    case .off: "行进中校准已关闭"
                    case .waiting: "等待可信行进参考"
                    case .collecting: "正在积累行进参考"
                    case .aided: "已按行进参考修正"
                    case .interrupted: "参考中断，等待重新匹配"
                    }
                    let reasonKey: String = switch c.reason {
                    case .mount: "未确认车载支架"
                    case .motion: "运动状态未稳定"
                    case .quality: "观测精度不足或速度过低"
                    case .direction: "缺少可靠地面方向"
                    case .inconsistent: "地面与运动观测不一致"
                    case .gap: "传感器时间断档"
                    case .reference: "等待带方向的地速观测"
                    }
                    let detail = c.phase == .aided || c.phase == .collecting ?
                        String(c.evidenceSeconds)+" s" : (c.phase == .off ? "" : L(reasonKey))
                    Label(L(key)+(detail.isEmpty ? "" : " · "+detail),
                          systemImage:"figure.walk")
                        .font(.caption).foregroundStyle(Color.rayMuted)
                        .accessibilityIdentifier("calibration.movingStatus")
                }
            }
        }
    }

    private var stage: some View {
        NavigationStage(engine:engine,display:display,hasPath:hasPath,camera:camera,showDepth:showDepth,
                        previewDepth:previewDepth,expandDepth:$expandDepth)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .clipShape(.rect(cornerRadius:26))
    }

    private var guidance: some View { RouteGuidance(engine:engine,map:engine.localization,display:display) }

    private func begin() {
        // Camera-free departure is deliberately immediate. The secondary
        // stationary-calibration button remains available before recording.
        if mode == .pureIMU && display == .camera { display = .orbit }
        guard engine.hasMotion else { sensorAlert = true; return }
        engine.startRecording()
    }

    private var actions: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) { displayModes; recordButton.fixedSize() }
            VStack(spacing:6) { displayModes; recordButton }
        }
    }

    // Padding a 32pt segmented picker does not enlarge the individual targets.
    // Give each display mode its own button. If the enlarged Start/Stop label
    // no longer fits beside them, wrap that action rather than squeeze the modes.
    private var displayModes: some View {
        HStack(spacing:0) {
            ForEach(showMap ? [Display.camera,.orbit,.plane,.map] : [.camera,.orbit,.plane],id:\.self) { option in
                DisplayModeButton(option:option,selected:display == option) { display = option }
                    .frame(minWidth:44,idealWidth:44,maxWidth:.infinity)
                    .frame(height:44)
            }
        }.background(Color.rayInset,in:Capsule())
    }

    private var recordButton: some View {
        Button {
            if recording { engine.finishTrip() } else { begin() }
        } label: {
            Label(L(recording ? "停止" : "开始"),systemImage:recording ? "stop.fill" : "location.fill")
                .font(.headline).lineLimit(1).minimumScaleFactor(0.8).frame(minWidth:78,minHeight:36)
                .foregroundStyle(recording ? Color.rayStop : Color.rayInk)
        }.buttonStyle(.glassProminent).tint(recording ? Color.rayInset : Color.rayAction)
    }
}

private struct DisplayModeButton: UIViewRepresentable {
    let option: Display
    let selected: Bool
    let select: () -> Void

    final class ModeButton: UIButton {
        var onChoose: (() -> Void)?
        @objc func choose() { onChoose?() }

        #if DEBUG && targetEnvironment(simulator)
        // Read only from this *visible control* when XCTest asks. This does not
        // change accessibility frames, invoke the action or generate events.
        override var accessibilityValue: String? {
            get {
                guard ProcessInfo.processInfo.arguments.contains("--audit-display-hit-target") else {
                    return super.accessibilityValue
                }
                return activeScreenTarget()?.record
            }
            set { super.accessibilityValue = newValue }
        }
        #endif
    }

    func makeUIView(context: Context) -> ModeButton {
        let button = ModeButton(frame:.zero)
        button.addTarget(button,action:#selector(ModeButton.choose),for:.primaryActionTriggered)
        return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ModeButton, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 44
        return CGSize(width:max(44,width),height:44)
    }

    func updateUIView(_ button: ModeButton, context: Context) {
        button.onChoose = select
        button.isSelected = selected
        button.accessibilityLabel = option.title
        button.accessibilityTraits = selected ? [.button,.selected] : .button
        var style = UIButton.Configuration.plain()
        style.cornerStyle = .capsule
        style.background.backgroundColor = selected ? UIColor(Color.raySelection) : .clear
        style.baseForegroundColor = selected ? .white : UIColor(Color.rayMuted)
        style.image = option.image
        button.configuration = style
    }
}

private struct SignalStatus: View {
    let engine: SensorFusionEngine
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    private var label: String {
        if engine.isRecording {
            if engine.transit || engine.motionStateStr == "Transit" { return "乘车" }
            if engine.localization.returning && !engine.positionUnreliable { return "原路回溯" }
            if engine.displayedSpeed(at:ProcessInfo.processInfo.systemUptime).source == .stationary { return "静止" }
            if engine.travelMode == .automatic {
                switch engine.detectedTravel {
                case .running: return "跑步"
                case .cycling: return "骑行"
                case .walking: return "步行"
                default: break
                }
            }
            return engine.cameraActive ? "融合导航" : "惯性导航"
        }
        if engine.statusText == "模拟轨迹" { return "模拟轨迹" }
        if engine.statusText == "Stopped" { return "已结束" }
        return mode == .fusion ? "融合导航" : "惯性导航"
    }
    var body: some View {
        let _ = engine.presentation.signal
        HStack(spacing:8) {
            Text(L(label)).font(.title2.bold()).foregroundStyle(.white)
            Image(systemName:"chevron.down").font(.caption.bold()).foregroundStyle(Color.rayMuted)
            let hz = engine.debugState.imuFPS
            if hz>0 {
                Text("\(Int(hz.rounded())) Hz").font(.caption.weight(.medium)).monospacedDigit()
                    .foregroundStyle(hz>=30 ? Color.rayMuted : Color.rayWarm)
            }
        }.lineLimit(1).minimumScaleFactor(0.68).frame(minHeight:44)
            .contentShape(Rectangle())
    }
}

private struct Readings: View {
    let engine: SensorFusionEngine
    private func value(_ title: String,_ reading: Double?,_ unit: String, estimated: Bool = false, source: String? = nil, empty: String = "—") -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(L(title)+(source.map { " · "+L($0) } ?? "")).foregroundStyle(Color.rayMuted).font(.subheadline)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                if let digits = NavigationReadout.decimal(reading) {
                    Text((estimated ? "≈" : "")+digits).font(.title2.weight(.semibold)).monospacedDigit()
                    Text(unit).font(.caption).foregroundStyle(Color.rayMuted)
                } else {
                    Text(L(empty)).font(.footnote.weight(.semibold)).lineLimit(3)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
    }

    var body: some View {
        let _ = engine.presentation.readings
        if engine.isRecording {
            // A single timestamp drives the column and its explanation, including
            // expiry when motion callbacks stall. Use real Text for both: the
            // dashboard button and VoiceOver read the same content.
            TimelineView(.periodic(from:.now,by:0.5)) { _ in
                panel(live:engine.displayedSpeed(at:ProcessInfo.processInfo.systemUptime))
            }
        } else {
            panel(live:nil)
        }
    }

    private func panel(live:PhoneSpeedDisplay.Reading?) -> some View {
        let d = engine.totalDistance
        let missing = live.flatMap { engine.dashboardSpeedMessage($0) }
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                value("累计距离",d<1000 ? d : d/1000,d<1000 ? "m" : "km")
                if let live {
                    value(live.source.frameLabel ?? "速度",live.speed,live.speed == nil ? "" : "m/s",
                          estimated:live.source.estimated,source:missing == nil ? engine.speedSourceLabel(live) : nil,
                          empty:missing?.state ?? "—")
                        .accessibilityIdentifier("navigation.currentSpeed")
                } else {
                    let point = engine.finalSpeedPoint
                    let speed = point?.recordedSpeed
                    value("末次记录速度",speed,speed == nil ? "" : "m/s",source:point?.groundSpeedSource)
                        .accessibilityIdentifier("navigation.finalSpeed")
                }
                value("相对高度",engine.currentPoint?.z ?? engine.previewHeight,"m",estimated:engine.heightUncertain)
            }
            if let missing {
                Text(verbatim:missing.reasons.map(L).joined(separator:" · "))
                    .font(.footnote).foregroundStyle(Color.rayMuted)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.padding(.horizontal,17).padding(.vertical,15)
            .rayPanel(22)
            .contentShape(.rect(cornerRadius:24))
    }
}

private struct ReturnControl: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    var body: some View {
        Button { engine.toggleBacktrack() } label: {
            Image(systemName:map.returning ? "arrow.uturn.left.circle.fill" : "arrow.uturn.left")
                .fontWeight(.semibold).frame(width:24,height:32).foregroundStyle(Color.rayInk)
        }.buttonStyle(.glassProminent).tint(map.returning ? Color.raySelection : Color.rayInset)
            .disabled(map.busy || map.searching || engine.waitingForEndpoint)
            .accessibilityLabel(L(map.returning ? "结束回溯" : "原路返回"))
            .accessibilityIdentifier(map.returning ? "navigation.retrace.active" : "navigation.retrace.start")
    }
}

private struct RouteMenu: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    let recording: Bool
    let camera: Bool
    let vehicle: Bool
    let hasPath: Bool
    @Binding var display: Display
    @AppStorage("showDepthInset") private var depth = true
    @AppStorage("sceneHUD") private var hud = false
    @AppStorage("retainJourneyWaypoints") private var retainWaypoints = false
    @State private var confirmErase = false
    @State private var eraseRoute = false

    var body: some View {
        Menu {
            Section("导航") {
                TravelPicker(engine:engine)
                Toggle(isOn:$depth) { Label("深度场景小窗",systemImage:"cube") }
                Toggle(isOn:$retainWaypoints) { Label("自动保留沿途定位点（最多三处）",systemImage:"mappin.and.ellipse") }
                Toggle(isOn:$hud) { Label("显示三维帧率",systemImage:"speedometer") }
            }
            if recording || map.endpointAvailable {
                Section("回溯") {
                    if recording {
                        Button {
                            engine.toggleBacktrack()
                        } label: {
                            Label(L(map.returning ? "结束回溯" : "原路返回"),systemImage:map.returning ? "stop.circle" : "arrow.uturn.left")
                        }.disabled(!hasPath || map.busy || map.searching || engine.waitingForEndpoint || (vehicle && !map.returning))
                        Button("保存终点并停止",systemImage:"flag") { engine.saveEndpointAndStop() }
                            .disabled(!camera || map.busy || map.searching || vehicle || !hasPath || engine.waitingForEndpoint)
                    } else if map.endpointAvailable {
                        Button("删除旧版终点",systemImage:"trash",role:.destructive) { eraseRoute = true }
                    }
                }
            }
            if (recording && camera) || map.available {
                Section("定位点") {
                    if recording && camera {
                        Button("保存定位点",systemImage:"mappin") { engine.saveCheckpoint() }
                            .disabled(map.busy || map.searching || vehicle || engine.waitingForEndpoint || map.endpoint)
                        if map.selectedAvailable {
                            Button("重扫并接续",systemImage:"viewfinder") { display = .camera; engine.findCheckpoint() }
                                .disabled(map.busy || map.searching || vehicle)
                        }
                    }
                    if map.available {
                        Button("删除定位点",systemImage:"trash",role:.destructive) { confirmErase = true }
                            .disabled(map.busy || map.searching)
                    }
                }
            }
        } label: { Image(systemName:"ellipsis").frame(width:24,height:32) }
        .raySecondary().accessibilityLabel("定位点与回溯")
        .alert("删除回溯路线？",isPresented:$eraseRoute) {
            Button("删除",role:.destructive) {
                guard !recording, map.endpointAvailable, !map.busy, !map.searching else { return }
                map.eraseEndpoint()
            }
            Button("取消",role:.cancel) {}
        }
        .alert("移除当前定位点？",isPresented:$confirmErase) {
            Button("仅移除当前定位点",role:.destructive) {
                guard map.available, !map.busy, !map.searching else { return }
                map.erase()
            }
            Button("取消",role:.cancel) {}
        } message: {
            Text("历史行程中保留的沿途地图不会被删除。要彻底清理，请在相应的历史记录中移除沿途地图。")
        }
    }
}


private struct NavigationStage: View {
    let engine: SensorFusionEngine
    let display: Display
    let hasPath: Bool
    let camera: Bool
    let showDepth: Bool
    let previewDepth: Bool
    @Binding var expandDepth: Bool
    @AppStorage("sceneHUD") private var hud = false
    private var movingVehicle: Bool { engine.transit || engine.motionStateStr == "Transit" }
    private var depth: Bool { previewDepth || (camera && engine.canShowLiveDepth && showDepth) }
    private var showCameraBackdrop:Bool {
        #if DEBUG && targetEnvironment(simulator)
        if previewDepth && ProcessInfo.processInfo.arguments.contains("--preview-camera-controls") { return true }
        #endif
        return !previewDepth
    }
    private var cameraMode: Bool { display == .camera && (camera || previewDepth) }
    #if DEBUG && targetEnvironment(simulator)
    private static let sampleCloud: CloudSnapshot = {
        var points = [SIMD4<Float>]()
        for i in 0..<72 {
            let x = Float(i)/14-2
            for j in 0..<48 {
                let y = Float(j)/12+1
                points.append(SIMD4(x,y,-0.72,0.7))
                points.append(SIMD4(x,5,Float(j)/16-0.72,0.85))
            }
        }
        return CloudSnapshot(revision:1,points:points)
    }()
    private var previewHUD: Bool { ProcessInfo.processInfo.arguments.contains("--preview-hud") }
    #endif

    private var statistics: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hud || previewHUD
        #else
        hud
        #endif
    }
    private var memory: CloudSnapshot? {
        #if DEBUG && targetEnvironment(simulator)
        if previewDepth || previewHUD || ProcessInfo.processInfo.arguments.contains("--preview-orbit-cloud") { return Self.sampleCloud }
        #endif
        return movingVehicle ? nil : engine.sceneDisplaySnapshot
    }

    var body: some View {
        let revision = engine.presentation.stage
        let goal = engine.guidanceTarget
        GeometryReader { geo in
            ZStack(alignment:.bottomTrailing) {
                Group {
                    if display == .map {
                        TripWorldMap(engine:engine,target:goal,live:engine.isRecording)
                            .equatable()
                    } else if cameraMode && showCameraBackdrop {
                        CameraFeed(session:engine.arSession,engine:engine,revision:revision)
                    } else {
                        if display == .plane {
                            TrajectoryCanvas(points:engine.renderPoints,bounds:engine.renderBounds,
                                             previous:engine.priorTrace,heading:engine.currentPoint?.displayedHeading,usesLiveHeading:true,
                                             northAngle:engine.geoReference?.sessionYaw ?? 0,destination:goal)
                        } else {
                            OrbitPanel(path:engine.trace,hud:statistics,destination:goal,memory:memory,
                                       showNavigationReadout:!cameraMode,routePoint:engine.currentPoint,
                                       north:engine.geoReference?.sessionYaw ?? 0,
                                       localHeading:engine.historyGuidanceRequested ? engine.selectedGoalHeading : engine.currentPoint?.displayedHeading)
                        }
                    }
                }.frame(width:geo.size.width,height:geo.size.height)
                if cameraMode {
                    if depth {
                        let expanded = expandDepth
                        let w = expanded ? geo.size.width : min(200,geo.size.width*0.50)
                        let h = expanded ? geo.size.height : min(w*0.88,geo.size.height*0.5)
                        DepthScene(session:engine.arSession,enabled:true,preview:previewDepth,memory:movingVehicle ? nil : (previewDepth ? memory : engine.sceneCameraDisplaySnapshot),
                                   origin:movingVehicle ? nil : previewDepth ? .zero : engine.worldOrigin,worldYaw:engine.worldYaw,
                                   singleFrameOnly:movingVehicle)
                            .frame(width:w,height:h)
                            .overlay(alignment:.bottomTrailing) {
                                Button { expandDepth.toggle() } label: {
                                    Image(systemName:expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                        .font(.caption.bold()).frame(width:24,height:26)
                                }.buttonStyle(.glass).padding(7).accessibilityLabel(L(expanded ? "缩小深度场景" : "展开深度场景"))
                            }
                            .clipShape(.rect(cornerRadius:22))
                            .overlay { RoundedRectangle(cornerRadius:22).stroke(.white.opacity(0.2),lineWidth:1) }
                            .padding(expanded ? 0 : 9)
                    }
                }
            }
        }
    }


}

struct OrbitLegend: View {
    let point: TrackingPoint?
    let north: Double
    let localHeading: Double?
    var body: some View {
        let heading = localHeading.flatMap { v -> Double? in
            let a = v+north*180 / .pi
            return a.isFinite ? NavigationReadout.normalized(a) : nil
        }
        ViewThatFits(in:.horizontal) {
            HStack(spacing:8) { distance.fixedSize(); Spacer(minLength:4); direction(heading).fixedSize() }
            VStack(alignment:.leading,spacing:3) { distance; direction(heading) }
                .frame(maxWidth:.infinity,alignment:.leading)
        }
        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Color.rayMuted)
        .padding(.vertical,5).padding(.horizontal,16).accessibilityElement(children:.contain)
    }
    private var distance: some View {
        HStack(spacing:5) {
            Image(systemName:"flag.fill").foregroundStyle(Color.rayAccent).accessibilityHidden(true)
            Text("距起点")
            Text(verbatim:point.map { NavigationReadout.range($0.distanceFromStart) } ?? "—").foregroundStyle(.white)
        }.accessibilityElement(children:.combine).accessibilityIdentifier("orbit.distance")
    }
    private func direction(_ heading:Double?) -> some View {
        HStack(spacing:5) {
            Image(systemName:heading == nil ? "location.slash" : "location.north.fill").rotationEffect(.degrees(heading ?? 0))
                .foregroundStyle(Color.rayAccent).accessibilityHidden(true)
            Text("航向")
            Text(verbatim:heading.map { "\(Int($0.rounded())%360)°" } ?? "—").foregroundStyle(.white)
        }.accessibilityElement(children:.combine).accessibilityIdentifier("orbit.heading")
    }
}

private struct DepartureView: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    @Binding var display: Display
    let controls: () -> Void
    let details: () -> Void
    let start: () -> Void
    let calibrate: () -> Void
    @AppStorage("cameraFreeMovingCalibration") private var moving = true
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("enableBackgroundRecording") private var background = true

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                HStack {
                    Text("导航").font(.largeTitle.bold())
                    Spacer()
                    Button(action:details) {
                        Image(systemName:"waveform.path").frame(width:24,height:32)
                    }.raySecondary().accessibilityLabel("传感器、模型与曲线")
                    RouteMenu(engine:engine,map:map,recording:false,camera:false,vehicle:engine.transit,
                              hasPath:false,display:$display)
                }.padding(.top,18)
                VStack(alignment:.leading,spacing:18) {
                    Label("导航模式",systemImage:"location").font(.headline)
                    Picker("导航模式",selection:$mode) {
                        Text("视觉融合").tag(CoreNavMode.fusion)
                        Text("无相机导航").tag(CoreNavMode.pureIMU)
                    }.pickerStyle(.segmented)
                    HStack {
                        Label("轨迹视图",systemImage:"viewfinder")
                        Spacer()
                        Picker("轨迹视图",selection:Binding(get:{ mode == .pureIMU && display == .camera ? Display.orbit : display },
                                                        set:{ display = $0 })) {
                            if mode == .fusion { Text("相机融合").tag(Display.camera) }
                            Text("三维轨迹").tag(Display.orbit)
                            Text("平面轨迹").tag(Display.plane)
                        }.labelsHidden().pickerStyle(.menu)
                    }
                    if mode == .pureIMU {
                        NativeSettingToggle("行进中校准",systemImage:"figure.walk",isOn:$moving,
                                            identifier:"departure.online")
                        StationaryCalibrationControl(action:calibrate)
                            .frame(maxWidth:.infinity,minHeight:44)
                    }
                    Button(action:start) {
                        Label(L(mode == .pureIMU ? "直接开始无相机记录" : "开始导航"),systemImage:"location.fill")
                            .font(.headline).foregroundStyle(Color.rayInk)
                            .frame(maxWidth:.infinity,minHeight:38)
                    }.rayPrimary().accessibilityIdentifier("navigation.depart")
                }.padding(20).rayPanel(26)
                VStack(spacing:0) {
                    HStack {
                        Label("出行方式",systemImage:"figure.walk")
                        Spacer()
                        TravelPicker(engine:engine).labelsHidden()
                    }.frame(minHeight:54)
                    Divider()
                    Toggle(isOn:$background) {
                        Label("后台记录",systemImage:"clock")
                    }.frame(minHeight:54)
                    Divider()
                    Button(action:controls) {
                        HStack {
                            Label("导航设置",systemImage:"slider.horizontal.3")
                            Spacer()
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(Color.rayMuted)
                        }.frame(minHeight:54).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("navigation.controls")
                }.padding(.horizontal,20).padding(.vertical,6).rayPanel(26)
                if let error = engine.archiveError {
                    Label(error,systemImage:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.rayWarm)
                }
            }.padding(.horizontal,16).padding(.bottom,16)
        }.scrollBounceBehavior(.basedOnSize)
    }
}

private struct RouteGuidance: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    let display: Display
    private var riding: Bool { engine.transit || engine.motionStateStr == "Transit" }
    private var status: String {
        switch engine.slamConfidence {
        case "Normal": return L("跟踪正常")
        case "Limited": return L("特征不足")
        case "晃动": return L("请放慢移动")
        case "对齐中": return L("略微倾斜手机")
        default: return L("对齐中")
        }
    }

    @ViewBuilder var body: some View {
        let _ = engine.presentation.readings
        if let error = engine.archiveError {
            Label(error,systemImage:"exclamationmark.triangle.fill").foregroundStyle(Color.rayWarm).font(.caption)
        } else if engine.isRecording && riding {
            Label(engine.travelStatus,systemImage:"car.fill").font(.caption.bold())
                .foregroundStyle(engine.relativeEstimate || engine.positionUnreliable ? Color.rayWarm : Color.rayAccent)
        } else if map.searching || engine.waitingForEndpoint {
            HStack {
                Label(engine.historyScanStatus ?? (map.searching && map.message != "请靠近原终点" && map.message != "请靠近已保存的沿途定位点" ? L("对准原场景") : L(map.message)),systemImage:"viewfinder")
                Spacer()
                if map.searching { ProgressView() }
                else { Button("重扫") { engine.findCheckpoint() }.raySecondary() }
            }.font(.subheadline).padding(.horizontal,10)
        } else if map.returning && !engine.canDisplayHistoryGuidance {
            Label("未找到可信的当前匹配，自动回溯已暂停",systemImage:"location.slash")
                .font(.caption).accessibilityIdentifier("trip.retrace.unavailable")
        } else if map.returning && (engine.positionUnreliable || engine.interruptedSamples || (map.pointGoal && !engine.selectedGoalPositionFresh)) {
            Label("等待可靠位置，回溯指引已暂停",systemImage:"location.slash")
                .font(.caption).foregroundStyle(Color.rayWarm)
        } else if let target = engine.guidanceTarget,let p = engine.currentPoint {
            let d = target-Vector(p.x,p.y,p.z)
            let history = engine.historyGuidanceRequested
            let heading = history ? engine.selectedGoalHeading : p.heading
            let leg = NavigationReadout.Leg(delta:d,localHeading:heading)
            HStack(spacing:10) {
                if let turn = leg?.turn {
                    Image(systemName:"location.north.fill").rotationEffect(.degrees(turn))
                } else { Image(systemName:history && heading == nil ? "location.slash" : "arrow.up.and.down") }
                VStack(alignment:.leading,spacing:3) {
                    Text(history && heading == nil ? L("方向不可用") : map.pointGoal ? LF("下一段：%@",leg?.instruction ?? L("方向不可用")) : leg?.instruction ?? L("回溯"))
                    if engine.automaticReturnDisplay == .found,let n=engine.confirmedHistoryOrdinal {
                        Text(LF("上次可信匹配附近：原始记录 #%lld",Int64(n))).font(.caption)
                            .accessibilityIdentifier("navigation.matchedOrdinal")
                    }
                    if let end = map.destination {
                        Text((engine.manualReturn ? "≈" : "")+LF(map.pointGoal ? "距目的地直线 %.1f m" : "距起点直线 %.1f m",simd_distance(end,Vector(p.x,p.y,p.z))))
                            .font(.caption).accessibilityIdentifier("navigation.directDistance")
                    }
                    Text((engine.manualReturn ? "≈" : "")+LF("沿路线剩余 %.1f m",map.distanceLeft)).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("navigation.remaining")
                }
                Spacer()
                Text((engine.heightUncertain ? "≈" : "")+LF("高差 %+.1f m",d.z)).foregroundStyle(Color.rayMuted)
            }.font(.subheadline.weight(.medium)).monospacedDigit().padding(14)
                .rayPanel(20)
                .accessibilityElement(children:.contain)
        } else if (map.message == "已回到起点" || map.message == "已到所选记录点") && engine.isRecording {
            Label(L(map.message),systemImage:"flag.fill").foregroundStyle(Color.rayAccent)
        } else if engine.cameraActive && (display == .camera || map.busy || map.message != "环视周围环境，建立定位点") {
            VStack(spacing:7) {
                HStack {
                    if map.progress>=1 && !map.busy && engine.totalDistance>=1 && map.message == "环视周围环境，建立定位点" {
                        Button { engine.saveEndpointAndStop() } label: {
                            Label("保存终点并停止",systemImage:"flag").foregroundStyle(Color.rayInk)
                        }.rayPrimary()
                    } else {
                        Text(map.message == "环视周围环境，建立定位点" ? L("原地环扫") : L(map.message))
                    }
                    Spacer(minLength:4)
                    Text(status).foregroundStyle(engine.slamConfidence=="Normal" ? Color.rayAccent : Color.rayWarm)
                }.font(.caption.weight(.medium)).lineLimit(2).minimumScaleFactor(0.75)
                if !map.busy {
                    HStack(spacing:12) {
                        ProgressView(value:map.progress).tint(Color.rayAccent)
                        Text(engine.depthLabel).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
            }.padding(13).rayPanel(20)
        } else if engine.isRecording && engine.interruptedSamples {
            Label("采样恢复中",systemImage:"clock.fill").font(.caption).foregroundStyle(Color.rayWarm)
        }
    }
}
