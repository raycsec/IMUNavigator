import SwiftUI
import simd

struct DashboardView: View {
    @EnvironmentObject private var engine: SensorFusionEngine
    var isVisible = true

    var body: some View {
        NavigationWorkspace(engine:engine,visible:isVisible,recording:engine.isRecording,
                            camera:engine.cameraActive,canMap:engine.presentation.hasMap,
                            vehicle:engine.transit || engine.presentation.riding,hasPath:engine.presentation.hasPath)
            .equatable()
    }
}

private enum Display: Int, Hashable {
    case camera, orbit, plane, map
    static var initial: Self {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--preview-2d") || args.contains("--preview-return") { return .plane }
        if args.contains("--preview-route") && !args.contains("--preview-depth") { return .orbit }
        #endif
        return .camera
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
    @State private var showDetails = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var showControls = ProcessInfo.processInfo.arguments.contains("--preview-controls")
    #else
    @State private var showControls = false
    #endif
    @State private var calibrate = false
    @State private var expandDepth = false
    @State private var sensorAlert = false
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("recordGNSS") private var gps = true
    @AppStorage("showDepthInset") private var showDepth = true
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var phase
    private var displayActive: Bool { visible && phase == .active && !showDetails && !calibrate && !showControls }
    private var showMap: Bool { canMap && gps }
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
                if vertical == .compact {
                    HStack(spacing:16) {
                        if displayActive { stage } else { Spacer() }
                        VStack(spacing:8) {
                            header
                            readings
                            Spacer(minLength:0)
                            guidance
                            actions
                        }.frame(width:310)
                    }.padding(.vertical,5).padding(.horizontal,12)
                } else {
                    VStack(spacing:12) {
                        header
                        readings
                        if displayActive { stage } else { Spacer() }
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
            else if engine.waitingForEndpoint { display = .camera }
        }
        .onChange(of:display) { _,_ in expandDepth = false }
        .onChange(of:mode) { _,next in
            if next == .pureIMU && display == .camera { display = .orbit }
            if next == .fusion && display == .orbit { display = .camera }
        }
        .sheet(isPresented:$showControls) {
            NavigationControls(engine:engine)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented:$showDetails) {
            NavigationStack {
                DebugPanelView(engine:engine,initialTab:hasPath ? 3 : 0)
                    .toolbar {
                        ToolbarItem(placement:.confirmationAction) { Button("完成") { showDetails = false } }
                    }
            }.presentationDetents([.large])
        }
        .sheet(isPresented:$calibrate) {
            CalibrationView(onCalibrationDone:{ engine.startRecording() }).environmentObject(engine)
        }
        .alert("无法开始记录",isPresented:$sensorAlert) {
            Button("知道了",role:.cancel) {}
        } message: { Text("请检查运动权限。") }
    }

    private var header: some View {
        HStack(spacing:9) {
            Button { showControls = true } label: {
                SignalStatus(engine:engine)
            }.buttonStyle(.plain).accessibilityLabel("导航设置").accessibilityIdentifier("navigation.controls")
            Spacer(minLength:0)
            if recording && hasPath && !vehicle {
                ReturnControl(engine:engine,map:engine.localization)
            }
            Button { showDetails = true } label: {
                Image(systemName:"waveform.path").frame(width:24,height:32)
            }.raySecondary().accessibilityLabel("传感器、模型与曲线")
            RouteMenu(engine:engine,map:engine.localization,recording:recording,camera:camera,vehicle:vehicle,
                      hasPath:hasPath,display:$display)
        }
    }

    private var readings: some View {
        Button { showDetails = true } label: { Readings(engine:engine) }
            .buttonStyle(.plain).accessibilityHint("轻点查看完整数据")
    }

    private var stage: some View {
        NavigationStage(engine:engine,display:display,hasPath:hasPath,camera:camera,showDepth:showDepth,
                        previewDepth:previewDepth,expandDepth:$expandDepth)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .clipShape(.rect(cornerRadius:26))
    }

    private var guidance: some View { RouteGuidance(engine:engine,map:engine.localization,display:display) }

    private var actions: some View {
        HStack(spacing:12) {
            Picker("视图",selection:$display) {
                Image(systemName:"camera").tag(Display.camera).accessibilityLabel("相机融合")
                Image(systemName:"cube").tag(Display.orbit).accessibilityLabel("三维轨迹")
                Image(systemName:"square.grid.2x2").tag(Display.plane).accessibilityLabel("平面轨迹")
                if showMap { Image(systemName:"map").tag(Display.map).accessibilityLabel("地理轨迹") }
            }.pickerStyle(.segmented).padding(7).glassEffect()
            Button {
                if recording { engine.stopRecording() }
                else if !engine.hasMotion { sensorAlert = true }
                else {
                    if mode == .pureIMU && display == .camera { display = .orbit }
                    if mode == .pureIMU && !AppSettings.shared.hasDoneRuntimeCalibration { calibrate = true }
                    else { engine.startRecording() }
                }
            } label: {
                Label(L(recording ? "停止" : "开始"),systemImage:recording ? "stop.fill" : "record.circle")
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8).frame(minWidth:78,minHeight:36)
                    .foregroundStyle(recording ? Color.white : Color.rayInk)
            }.buttonStyle(.glassProminent).tint(recording ? Color.rayStop : Color.rayAction)
        }
    }
}

private struct SignalStatus: View {
    let engine: SensorFusionEngine
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    private var label: String {
        if engine.isRecording {
            if engine.transit || engine.motionStateStr == "Transit" { return "乘车" }
            if engine.localization.returning && !engine.positionUnreliable { return "原路回溯" }
            if engine.isZUPTActive { return "静止" }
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
        HStack(spacing:9) {
            Image(systemName:engine.isRecording ? "record.circle.fill" : "location.fill")
                .foregroundStyle(Color.rayAccent)
            Text(L(label)).font(.subheadline.bold())
            let hz = engine.debugState.imuFPS
            if hz>0 {
                Text("\(Int(hz.rounded())) Hz").font(.caption.bold()).monospacedDigit()
                    .foregroundStyle(hz>=30 ? Color.rayAccent : .orange)
            }
            Image(systemName:"chevron.down").font(.caption2.bold()).foregroundStyle(Color.rayAccent)
        }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal,12).frame(height:44)
            .contentShape(Capsule()).glassEffect(.regular.interactive())
    }
}

private struct Readings: View {
    let engine: SensorFusionEngine
    private func value(_ title: String,_ reading: Double?,_ unit: String, estimated: Bool = false) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(L(title)).foregroundStyle(.white.opacity(0.72)).font(.caption.weight(.medium))
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(reading.map { (estimated ? "≈" : "")+String(format:"%.1f",$0) } ?? "—")
                    .font(.system(.title2,design:.rounded,weight:.semibold)).monospacedDigit()
                Text(unit).font(.caption2.weight(.medium)).foregroundStyle(Color.rayAccent)
            }
        }.lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
    }

    var body: some View {
        let _ = engine.presentation.readings
        let d = engine.totalDistance
        HStack(spacing:10) {
            value("累计距离",d<1000 ? d : d/1000,d<1000 ? "m" : "km")
            if engine.isRecording && engine.positionUnreliable {
                value("速度",nil,"m/s")
            } else {
                value("速度",engine.currentSpeed,"m/s")
            }
            value("相对高度",engine.currentPoint?.z ?? engine.previewHeight,"m",estimated:engine.heightUncertain)
        }.padding(.horizontal,17).padding(.vertical,15)
            .glassEffect(.regular.tint(Color.rayCard.opacity(0.74)).interactive(),in:.rect(cornerRadius:24))
            .contentShape(.rect(cornerRadius:24))
    }
}

private struct ReturnControl: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    var body: some View {
        Button { engine.toggleBacktrack() } label: {
            Image(systemName:map.returning ? "stop.circle" : "arrow.uturn.left")
                .fontWeight(.semibold).frame(width:24,height:32).foregroundStyle(Color.rayInk)
        }.buttonStyle(.glassProminent).tint(map.returning ? Color.rayWarm : Color.rayAction)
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
    @State private var confirmErase = false
    @State private var eraseRoute = false

    var body: some View {
        Menu {
            Section("导航") {
                TravelPicker(engine:engine)
                Toggle(isOn:$depth) { Label("深度场景小窗",systemImage:"cube") }
                Toggle(isOn:$hud) { Label("三维渲染统计",systemImage:"speedometer") }
            }
            if recording || map.endpointAvailable || map.available {
                Section("回溯") {
                    if recording {
                        Button {
                            engine.toggleBacktrack()
                        } label: {
                            Label(L(map.returning ? "结束回溯" : "原路返回"),systemImage:map.returning ? "stop.circle" : "arrow.uturn.left")
                        }.disabled(!hasPath || map.busy || map.searching || engine.waitingForEndpoint || (vehicle && !map.returning))
                        Button("保存终点并停止",systemImage:"flag") { engine.saveEndpointAndStop() }
                            .disabled(!camera || map.busy || map.searching || vehicle || !hasPath || engine.waitingForEndpoint)
                    } else {
                        Button("从终点回溯",systemImage:"arrow.uturn.left") {
                            display = .camera
                            engine.startReturnFromCheckpoint()
                        }.disabled(map.busy || vehicle)
                        if map.endpointAvailable {
                            Button("删除回溯路线",systemImage:"trash",role:.destructive) { eraseRoute = true }
                        }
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
        .confirmationDialog("删除回溯路线？",isPresented:$eraseRoute,titleVisibility:.visible) {
            Button("删除",role:.destructive) { map.eraseEndpoint() }
        }
        .confirmationDialog("删除定位点和地图？",isPresented:$confirmErase) {
            Button("删除定位点",role:.destructive) { map.erase() }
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
    private var depth: Bool { previewDepth || (camera && engine.hasSceneDepth && showDepth && !movingVehicle) }
    private var cameraMode: Bool { display == .camera && (camera || previewDepth) }

    var body: some View {
        let revision = engine.presentation.stage
        let goal = movingVehicle ? nil : engine.localization.target
        GeometryReader { geo in
            ZStack(alignment:.bottomTrailing) {
                Group {
                    if display == .map, let ref = engine.geoReference {
                        WorldMapView(reference:ref,points:engine.trace,target:goal,live:engine.isRecording)
                            .equatable()
                    } else if cameraMode && !previewDepth {
                        CameraFeed(session:engine.arSession,engine:engine,revision:revision)
                    } else if hasPath || engine.isRecording {
                        if display == .plane {
                            TrajectoryCanvas(points:engine.renderPoints,bounds:engine.renderBounds,
                                             previous:engine.priorTrace,heading:engine.currentPoint?.heading,
                                             northAngle:engine.geoReference?.sessionYaw ?? 0,destination:goal)
                        } else {
                            SpatialScene(path:engine.trace,hud:hud,destination:goal)
                                .overlay(alignment:.top) {
                                    if let p = engine.currentPoint, !cameraMode && !hud && geo.size.height>190 {
                                        OrbitLegend(point:p,north:engine.geoReference?.sessionYaw ?? 0)
                                    }
                                }
                        }
                    } else {
                        StartGuide(engine:engine,map:engine.localization,display:display)
                    }
                }.frame(width:geo.size.width,height:geo.size.height)
                if cameraMode && !movingVehicle {
                    if depth {
                        let expanded = expandDepth
                        let w = expanded ? geo.size.width : min(200,geo.size.width*0.50)
                        let h = expanded ? geo.size.height : min(w*0.88,geo.size.height*0.5)
                        DepthScene(session:engine.arSession,enabled:true,preview:previewDepth)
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
                    } else if hasPath {
                        SpatialScene(path:engine.trace,hud:false,inset:true,destination:goal)
                            .frame(width:geo.size.width*0.43,height:min(140,geo.size.height*0.40))
                            .background(.black.opacity(0.55),in:.rect(cornerRadius:20)).clipShape(.rect(cornerRadius:20)).padding(9)
                    }
                }
            }
        }
    }
}

private struct OrbitLegend: View {
    let point: TrackingPoint
    let north: Double

    var body: some View {
        let heading = NavigationReadout.normalized(point.heading+north*180 / .pi)
        HStack(spacing:7) {
            Image(systemName:"flag.fill").foregroundStyle(.orange)
            Text("距起点")
            Text(NavigationReadout.range(point.distanceFromStart)).foregroundStyle(.white)
            Spacer(minLength:8)
            Image(systemName:"location.north.fill").rotationEffect(.degrees(heading)).foregroundStyle(Color.rayAccent)
            Text("航向")
            Text("\(Int(heading.rounded())%360)°").foregroundStyle(.white)
        }.lineLimit(1).minimumScaleFactor(0.75).font(.caption.weight(.medium))
            .monospacedDigit().foregroundStyle(.white.opacity(0.7))
            .padding(.vertical,14).padding(.horizontal,16).allowsHitTesting(false)
    }
}

private struct StartGuide: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    let display: Display
    var body: some View {
        VStack(spacing:20) {
            ViewThatFits(in:.vertical) {
                Image("RaysecBrand").resizable().frame(width:76,height:76)
                    .clipShape(.rect(cornerRadius:19))
                EmptyView()
            }
            Text(L(display == .plane ? "平面轨迹" : display == .orbit ? "空间轨迹" : "准备出发"))
                .font(.title2.bold())
            if map.endpointAvailable || map.available {
                Button { engine.startReturnFromCheckpoint() } label: {
                    Label("从终点回溯",systemImage:"arrow.uturn.left")
                        .font(.subheadline.weight(.semibold)).frame(minWidth:104,minHeight:34).foregroundStyle(Color.rayInk)
                }.rayPrimary().disabled(engine.transit)
            }
        }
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
                Label(map.searching ? L("对准原场景") : L(map.message),systemImage:"viewfinder")
                Spacer()
                if map.searching { ProgressView() }
                else { Button("重扫") { engine.findCheckpoint() }.raySecondary() }
            }.font(.subheadline).padding(.horizontal,10)
        } else if let target = map.target,let p = engine.currentPoint {
            let d = target-Vector(p.x,p.y,p.z)
            let leg = NavigationReadout.Leg(delta:d,localHeading:p.heading)
            HStack(spacing:10) {
                if let turn = leg?.turn {
                    Image(systemName:"location.north.fill").rotationEffect(.degrees(turn))
                } else { Image(systemName:"arrow.up.and.down") }
                VStack(alignment:.leading,spacing:3) {
                    Text(leg?.instruction ?? L("回溯"))
                    Text(LF("剩余 %.1f m",map.distanceLeft)).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("navigation.remaining")
                }
                Spacer()
                Text((engine.heightUncertain ? "≈" : "")+LF("高差 %+.1f m",d.z))
            }.font(.subheadline.weight(.medium)).monospacedDigit().padding(14)
                .rayPanel(20)
                .accessibilityElement(children:.contain)
        } else if !engine.isRecording && map.endpointAvailable && !engine.renderPoints.isEmpty {
            Button { engine.startReturnFromCheckpoint() } label: {
                Label("从终点回溯",systemImage:"arrow.uturn.left").foregroundStyle(Color.rayInk)
            }.rayPrimary().disabled(engine.transit)
        } else if map.message == "已回到起点" && engine.isRecording {
            Label("已回到起点",systemImage:"flag.fill").foregroundStyle(Color.rayAccent)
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
