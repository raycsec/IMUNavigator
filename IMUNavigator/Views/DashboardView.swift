import SwiftUI
import simd

struct DashboardView: View {
    @EnvironmentObject private var engine: SensorFusionEngine
    var isVisible = true

    var body: some View {
        NavigationWorkspace(engine:engine,visible:isVisible,recording:engine.isRecording,
                            camera:engine.cameraActive,canMap:engine.presentation.hasMap,
                            vehicle:engine.transit,hasPath:engine.presentation.hasPath)
            .equatable()
    }
}

private enum Display: Int, Hashable {
    case camera, orbit, plane, map
    static var initial: Self {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--preview-2d") { return .plane }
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
    @State private var calibrate = false
    @State private var expandDepth = false
    @State private var sensorAlert = false
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("recordGNSS") private var gps = true
    @AppStorage("showDepthInset") private var showDepth = true
    @Environment(\.verticalSizeClass) private var vertical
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
            LinearGradient(colors:[Color(red:0.035,green:0.11,blue:0.145),Color(red:0.016,green:0.065,blue:0.092)],
                           startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            RadialGradient(colors:[.teal.opacity(0.14),.clear],center:.trailing,startRadius:4,endRadius:420)
                .ignoresSafeArea().allowsHitTesting(false)
            if visible {
                if vertical == .compact {
                    HStack(spacing:16) {
                        if !showDetails && !calibrate { stage } else { Spacer() }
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
                        if !showDetails && !calibrate { stage } else { Spacer() }
                        guidance
                        actions
                    }.padding(.horizontal,16).padding(.top,6).padding(.bottom,12)
                }
            }
        }
        .foregroundStyle(.white)
        .onChange(of:visible && !showDetails && !calibrate,initial:true) { _,active in
            engine.displayDashboard(active)
        }
        .onDisappear { engine.displayDashboard(false) }
        .onChange(of:showMap) { _,ok in if !ok && display == .map { display = .plane } }
        .onChange(of:camera) { _,on in if !on { expandDepth = false } }
        .onChange(of:display) { _,_ in expandDepth = false }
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
        } message: { Text("当前设备没有可用的运动数据。请检查运动与健身权限。") }
    }

    private var header: some View {
        HStack(spacing:9) {
            SignalStatus(engine:engine)
            Spacer(minLength:0)
            Button { showDetails = true } label: {
                Image(systemName:"waveform.path.ecg").frame(width:24,height:32)
            }.buttonStyle(.glass).accessibilityLabel("传感器、模型与曲线")
            RouteMenu(engine:engine,map:engine.localization,recording:recording,camera:camera,vehicle:vehicle,
                      hasPath:hasPath,display:$display)
        }
    }

    private var readings: some View {
        Readings(engine:engine).onTapGesture { showDetails = true }.accessibilityHint("轻点查看完整数据")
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
                Label(recording ? "停止" : "开始",systemImage:recording ? "stop.fill" : "record.circle")
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8).frame(minWidth:78,minHeight:36)
            }.buttonStyle(.glassProminent).tint(recording ? .red : .mint)
                .foregroundStyle(recording ? Color.white : Color.black)
        }
    }
}

private struct SignalStatus: View {
    let engine: SensorFusionEngine
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    private var label: String {
        if engine.isRecording {
            if engine.transit || engine.motionStateStr == "Transit" { return "乘车" }
            if engine.isZUPTActive { return "静止" }
            return engine.cameraActive ? "融合导航" : "惯性导航"
        }
        if engine.statusText == "模拟轨迹" { return "模拟轨迹" }
        if engine.statusText == "Stopped" { return "已结束" }
        return mode == .fusion ? "融合导航" : "惯性导航"
    }
    var body: some View {
        let _ = engine.presentation.signal
        HStack(spacing:9) {
            Image(systemName:engine.isRecording ? "record.circle.fill" : "location.north.line.fill")
                .foregroundStyle(.mint)
            Text(label).font(.subheadline.bold())
            let hz = engine.debugState.imuFPS
            if hz>0 {
                Text("\(Int(hz.rounded())) Hz").font(.caption.bold()).monospacedDigit()
                    .foregroundStyle(hz>=30 ? Color.mint : .orange)
            }
        }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal,15).frame(height:43).glassEffect()
    }
}

private struct Readings: View {
    let engine: SensorFusionEngine
    private func value(_ title: String,_ reading: Double,_ unit: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(.white.opacity(0.72)).font(.caption.weight(.medium))
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(reading,format:.number.precision(.fractionLength(1)))
                    .font(.system(.title2,design:.rounded,weight:.semibold)).monospacedDigit()
                Text(unit).font(.caption2.weight(.medium)).foregroundStyle(.mint)
            }
        }.lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
    }

    var body: some View {
        let _ = engine.presentation.readings
        let d = engine.totalDistance
        HStack(spacing:10) {
            value("累计距离",d<1000 ? d : d/1000,d<1000 ? "m" : "km")
            value("当前速度",engine.currentSpeed,"m/s")
            value("相对高度",engine.currentPoint?.z ?? engine.previewHeight,"m")
        }.padding(.horizontal,17).padding(.vertical,13)
            .glassEffect(.regular,in:.rect(cornerRadius:24)).contentShape(Rectangle())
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

    var body: some View {
        Menu {
            Section("导航") {
                Toggle(isOn:Binding(get:{ engine.transit },set:{ engine.transit = $0 })) {
                    Label("乘车模式",systemImage:"car.fill")
                }
                Toggle(isOn:$depth) { Label("深度场景小窗",systemImage:"cube.transparent") }
                Toggle(isOn:$hud) { Label("三维渲染统计",systemImage:"speedometer") }
            }
            Section("环扫定位") {
                if recording {
                    Button("保存定位点",systemImage:"mappin.and.ellipse") { engine.saveCheckpoint() }
                        .disabled(!camera || map.busy || map.searching || vehicle)
                    Button("保存终点并停止",systemImage:"flag.checkered") { engine.saveEndpointAndStop() }
                        .disabled(!camera || map.busy || map.searching || vehicle)
                    Button("重扫并接续",systemImage:"viewfinder") { display = .camera; engine.findCheckpoint() }
                        .disabled(!map.available || !camera || map.busy || map.searching || vehicle)
                    Button {
                        map.backtrack(engine.trace)
                    } label: {
                        Label(map.returning ? "结束回溯" : "沿轨迹回溯",systemImage:map.returning ? "stop.circle" : "arrow.uturn.left")
                    }.disabled(!map.returning && !hasPath)
                } else {
                    Button("从已存终点回溯",systemImage:"arrow.uturn.left.circle") {
                        display = .camera
                        engine.startReturnFromCheckpoint()
                    }.disabled(!map.available || map.busy || vehicle)
                }
                Button("删除定位点",systemImage:"trash",role:.destructive) { confirmErase = true }
                    .disabled(!map.available || map.busy || map.searching)
            }
        } label: { Image(systemName:"ellipsis").frame(width:24,height:32) }
        .buttonStyle(.glass).accessibilityLabel("定位点与回溯")
        .confirmationDialog("删除本机定位点和对应地图？",isPresented:$confirmErase) {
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
        GeometryReader { geo in
            ZStack(alignment:.bottomTrailing) {
                Group {
                    if display == .map, let ref = engine.geoReference {
                        WorldMapView(reference:ref,points:engine.trace,target:engine.localization.target,live:engine.isRecording)
                            .equatable()
                    } else if cameraMode && !previewDepth {
                        CameraFeed(session:engine.arSession,engine:engine,revision:revision)
                    } else if hasPath || engine.isRecording {
                        if display == .plane {
                            TrajectoryCanvas(points:engine.renderPoints,bounds:engine.renderBounds,
                                             previous:engine.priorTrace,heading:engine.currentPoint?.heading,
                                             northAngle:engine.geoReference?.sessionYaw ?? 0)
                        } else {
                            SpatialScene(path:engine.trace,hud:hud)
                                .overlay(alignment:.top) {
                                    if let p = engine.currentPoint, !cameraMode && !hud && geo.size.height>190 {
                                        OrbitLegend(point:p,north:engine.geoReference?.sessionYaw ?? 0)
                                    }
                                }
                        }
                    } else {
                        StartGuide(engine:engine,display:display)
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
                                }.buttonStyle(.glass).padding(7).accessibilityLabel(expanded ? "缩小深度场景" : "展开深度场景")
                            }
                            .clipShape(.rect(cornerRadius:22))
                            .overlay { RoundedRectangle(cornerRadius:22).stroke(.white.opacity(0.2),lineWidth:1) }
                            .padding(expanded ? 0 : 9)
                    } else if hasPath {
                        SpatialScene(path:engine.trace,hud:false,inset:true)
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
            Image(systemName:"location.north.fill").rotationEffect(.degrees(heading)).foregroundStyle(.mint)
            Text("航向")
            Text("\(Int(heading.rounded())%360)°").foregroundStyle(.white)
        }.lineLimit(1).minimumScaleFactor(0.75).font(.caption.weight(.medium))
            .monospacedDigit().foregroundStyle(.white.opacity(0.7))
            .padding(.vertical,14).padding(.horizontal,16).allowsHitTesting(false)
    }
}

private struct StartGuide: View {
    let engine: SensorFusionEngine
    let display: Display
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("enableBackgroundRecording") private var background = true
    var body: some View {
        ViewThatFits(in:.vertical) {
            VStack(spacing:18) {
                Image("RaysecBrand").resizable().frame(width:80,height:80)
                    .clipShape(.rect(cornerRadius:20)).shadow(color:.black.opacity(0.3),radius:16,y:8)
                title
                HStack(spacing:16) {
                    Label(mode == .fusion ? "视觉融合" : "惯性传感",systemImage:mode == .fusion ? "viewfinder" : "waveform")
                    Label(background ? "允许后台" : "仅前台",systemImage:background ? "moon.fill" : "sun.max")
                }.foregroundStyle(.mint).font(.caption.weight(.medium))
            }
            title
        }
    }

    private var title: some View {
        VStack(spacing:8) {
            Text(display == .plane ? "平面轨迹" : display == .orbit ? "空间轨迹" : "准备出发")
                .font(.title2.bold())
            Text(mode == .fusion ? "开始后，缓慢环视周围建立定位点" : "开始前，将设备平放并保持静止")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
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
        case "Normal": return "追踪正常"
        case "Limited": return "特征不足"
        case "晃动": return "请放慢移动"
        case "对齐中": return "请稳定相机并略微倾斜"
        default: return "等待对齐"
        }
    }

    @ViewBuilder var body: some View {
        let _ = engine.presentation.readings
        if let error = engine.archiveError {
            Label(error,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
        } else if let target = map.target,let p = engine.currentPoint {
            let d = target-Vector(p.x,p.y,p.z)
            let turn = atan2(d.x,d.y)*180 / .pi-p.heading
            HStack(spacing:10) {
                Image(systemName:"location.north.fill").rotationEffect(.degrees(turn)).foregroundStyle(.mint)
                Text("回溯 · 下一点 \(length(d),specifier:"%.1f") m")
                Spacer()
                Text("高差 \(d.z,specifier:"%+.1f") m")
            }.font(.subheadline.weight(.medium)).monospacedDigit().padding(14).glassEffect()
        } else if engine.isRecording && riding {
            Label("乘车中 · 已暂停车厢视觉约束",systemImage:"car.fill").font(.caption.bold()).foregroundStyle(.orange)
        } else if engine.cameraActive && (display == .camera || map.searching || map.busy || map.message != "环视周围环境，建立定位点") {
            VStack(spacing:7) {
                HStack {
                    Text(map.progress>=1 && map.message == "环视周围环境，建立定位点" ? "环扫完成，可保存定位点" : map.message)
                    Spacer(minLength:4)
                    Text(status).foregroundStyle(engine.slamConfidence=="Normal" ? Color.mint : .orange)
                }.font(.caption.weight(.medium)).minimumScaleFactor(0.8)
                if !map.searching && !map.busy {
                    HStack(spacing:12) {
                        ProgressView(value:map.progress).tint(.mint)
                        Text(engine.depthLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
            }.padding(13).glassEffect(.regular,in:.rect(cornerRadius:20))
        } else if engine.isRecording && engine.depthLabel.contains("断档") {
            Label("采样中断 · 正在核对方向",systemImage:"clock.fill").font(.caption).foregroundStyle(.orange)
        }
    }
}
