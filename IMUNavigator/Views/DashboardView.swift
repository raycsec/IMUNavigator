import SwiftUI
import Charts
import simd

struct DashboardView: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var body: some View { Cockpit(map:engine.localization) }
}

struct Cockpit: View {
    @EnvironmentObject var engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    @State private var calibration = false
    @State private var panel = false
    @State private var display = 0
    @State private var confirmErase = false
    @AppStorage("sceneHUD") var hud = false
    @AppStorage("recordGNSS") private var recordGNSS = true
    @Environment(\.verticalSizeClass) private var height
    private var canMap: Bool { recordGNSS && engine.geoReference != nil }

    var body: some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.03,green:0.09,blue:0.17),Color(red:0.04,green:0.23,blue:0.26),.black],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            if engine.cameraActive && display == 0 {
                CameraFeed(session:engine.arSession,engine:engine).ignoresSafeArea()
                LinearGradient(colors:[.black.opacity(0.4),.clear,.black.opacity(0.6)],startPoint:.top,endPoint:.bottom).ignoresSafeArea().allowsHitTesting(false)
            } else if display == 2 {
                TrajectoryCanvas(points:engine.renderPoints,bounds:engine.renderBounds)
            } else if display != 3 {
                SpatialScene(path:engine.trace,hud:hud)
            }
            GlassEffectContainer(spacing:12) {
                VStack(spacing:12) {
                    top
                    if height != .compact { stats }
                    if display == 3,recordGNSS,let reference = engine.geoReference {
                        WorldMapView(reference:reference,points:engine.trace,target:map.target,live:engine.isRecording)
                            .equatable().frame(maxHeight:.infinity)
                    } else {
                        Spacer(minLength:0)
                    }
                    if engine.cameraActive && display == 0 && height != .compact {
                        HStack {
                            Spacer()
                            SpatialScene(path:engine.trace,hud:hud,inset:true)
                                .frame(width:165,height:155)
                                .background(.black.opacity(0.3),in:.rect(cornerRadius:24))
                                .glassEffect(.clear,in:.rect(cornerRadius:24))
                        }
                    }
                    if let error = engine.archiveError {
                        Text(error).font(.caption).padding().glassEffect()
                    }
                    if height != .compact && ((engine.cameraActive && display != 3) || map.returning) { guidance }
                    controls
                }.padding(.horizontal,16).padding(.vertical,10)
            }
        }
        .foregroundStyle(.white)
        .onChange(of:canMap) { _,available in
            if !available && display == 3 { display = 1 }
        }
        .sheet(isPresented:$panel) { MetricsPanel().presentationDetents([.medium,.large]) }
        .sheet(isPresented:$calibration) { CalibrationView(onCalibrationDone:{ engine.startRecording() }).environmentObject(engine) }
        .confirmationDialog("删除本机保存的定位点和地图？",isPresented:$confirmErase) {
            Button("删除定位点",role:.destructive) { map.erase() }
        }
    }

    var top: some View {
        HStack {
            HStack(spacing:8) {
                Image(systemName:engine.isRecording ? "record.circle.fill" : "circle").foregroundStyle(engine.isRecording ? Color.mint : .secondary).accessibilityHidden(true)
                Text(engine.statusText)
                Text(String(format:"%.0f Hz",engine.debugState.imuFPS)).monospacedDigit().foregroundStyle(engine.debugState.imuFPS>30 ? Color.mint : .orange)
            }.font(.caption.bold()).padding(13).glassEffect()
            Spacer()
            Button { panel = true } label: { Image(systemName:"waveform.path.ecg").frame(width:28,height:32) }.buttonStyle(.glass).accessibilityLabel("数据图表")
            Menu {
                Toggle(isOn:$engine.transit) { Label("乘车模式",systemImage:"car.fill") }
                Toggle(isOn:$hud) { Label("渲染统计",systemImage:"speedometer") }
                Button("保存环扫定位点",systemImage:"mappin.and.ellipse") { engine.saveCheckpoint() }.disabled(!engine.cameraActive || map.busy || map.searching)
                if engine.isRecording && engine.cameraActive {
                    Button("保存终点并停止",systemImage:"flag.checkered") { engine.saveEndpointAndStop() }
                        .disabled(map.busy || map.searching || engine.transit)
                }
                Button("重扫并接续",systemImage:"viewfinder") { engine.findCheckpoint() }.disabled(!map.available || !engine.cameraActive || map.busy || engine.transit)
                if engine.isRecording {
                    Button { map.backtrack(engine.trace) } label: {
                        Label(map.returning ? "结束回溯" : "沿轨迹回溯",systemImage:map.returning ? "stop.circle" : "arrow.uturn.left")
                    }
                        .disabled(!map.returning && engine.trace.isEmpty)
                } else if map.available {
                    Button("从终点回溯",systemImage:"arrow.uturn.left.circle") { display = 0; engine.startReturnFromCheckpoint() }
                        .disabled(map.busy || map.searching || engine.transit)
                }
                Button("清除定位点",systemImage:"trash",role:.destructive) { confirmErase = true }.disabled(!map.available || map.busy)
            } label: { Image(systemName:"ellipsis").frame(width:28,height:32) }.buttonStyle(.glass).accessibilityLabel("定位点与回溯")
        }
    }

    func metric(_ title: String,_ value: Double,_ unit: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(.secondary).font(.caption)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(value,format:.number.precision(.fractionLength(1))).font(.title2.weight(.semibold)).monospacedDigit()
                Text(unit).font(.caption2)
            }.lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var stats: some View {
        HStack {
            metric("累计距离",engine.totalDistance,"m")
            metric("速度",engine.currentSpeed,"m/s")
            metric("相对高度",engine.currentPoint?.z ?? engine.previewHeight,"m")
        }.padding(16).glassEffect(.regular,in:.rect(cornerRadius:25))
    }

    var guidance: some View {
        VStack(spacing:8) {
            if let target = map.target, let p = engine.currentPoint {
                let d = target-Vector(p.x,p.y,p.z)
                let angle = atan2(d.x,d.y)*180 / .pi
                HStack {
                    Image(systemName:"location.north.fill").rotationEffect(.degrees(angle-p.heading))
                    Text(String(format:"沿原路返回  %.1f m   高差 %+.1f m",length(d),d.z))
                }
            } else {
                HStack {
                    Text(engine.motionStateStr == "Transit" ? "乘车中 · 暂停车厢视觉约束" : map.message)
                    Spacer()
                    Text(engine.slamConfidence).foregroundStyle(.secondary)
                }
                if engine.motionStateStr != "Transit" && !map.searching {
                    Text(engine.depthLabel).font(.caption2).foregroundStyle(.secondary)
                    ProgressView(value:map.progress).tint(.mint)
                }
            }
        }.font(.caption.weight(.medium)).padding(14).glassEffect(.regular,in:.rect(cornerRadius:21))
    }
    var controls: some View {
        HStack(spacing:12) {
            Picker("视图",selection:$display) {
                Image(systemName:"camera").tag(0).accessibilityLabel("融合")
                Image(systemName:"cube").accessibilityLabel("三维轨迹").tag(1)
                Image(systemName:"square.grid.2x2").accessibilityLabel("平面轨迹").tag(2)
                if canMap { Image(systemName:"map").accessibilityLabel("地图").tag(3) }
            }.pickerStyle(.segmented).padding(6).glassEffect()
            Button {
                if engine.isRecording { engine.stopRecording() }
                else if AppSettings.shared.coreNavMode == .pureIMU && !AppSettings.shared.hasDoneRuntimeCalibration { calibration = true }
                else { engine.startRecording() }
            } label: {
                Label(engine.isRecording ? "停止" : "开始",systemImage:engine.isRecording ? "stop.fill" : "record.circle").font(.headline).frame(minWidth:78,minHeight:34)
            }.buttonStyle(.glassProminent).tint(engine.isRecording ? .red : .teal)
        }
    }
}

struct MetricsPanel: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var body: some View {
        ScrollView {
            HStack {
                Text(engine.navState).bold()
                Spacer()
                Text(engine.motionStateStr)
                Text(engine.memorySizeText)
            }.padding()
            if let p = engine.currentPoint {
                Text(String(format:"E %.2f   N %.2f   Z %.2f m   %.0f°",p.x,p.y,p.z,p.heading)).font(.footnote.monospaced())
            }
            VStack(alignment: .leading) {
                let firstTime = engine.chartPoints.first?.timestamp ?? 0
                if AppSettings.shared.showAltitudeChart {
                    Label("相对高度 (m)", systemImage: "arrow.up.and.down").font(.caption).foregroundColor(.gray)
                    Chart {
                        if engine.chartPoints.isEmpty { LineMark(x: .value("Time", 0), y: .value("Alt", 0)).foregroundStyle(.clear) }
                        ForEach(engine.chartPoints) { point in LineMark(x: .value("Time", point.timestamp - firstTime), y: .value("Alt", point.z)).foregroundStyle(.blue) }
                    }.chartXAxis(.hidden).frame(height: 35)
                }
                if AppSettings.shared.showErrorChart {
                    Label(AppSettings.shared.errorChartMode == .cumulative ? "累计不确定度估计 (m)" : "近一秒不确定度估计 (m)", systemImage: "chart.line.uptrend.xyaxis").font(.caption).foregroundColor(.gray)
                    Chart {
                        if engine.chartPoints.isEmpty { AreaMark(x: .value("Time", 0), y: .value("Err", 0)).foregroundStyle(.clear) }
                        ForEach(engine.chartPoints) { point in
                            let yVal = AppSettings.shared.errorChartMode == .cumulative ? point.cumulativeError : (point.instantaneousError ?? 0.0)
                            AreaMark(x: .value("Time", point.timestamp - firstTime), y: .value("Err", yVal)).foregroundStyle(.red.opacity(0.3))
                        }
                    }.chartXAxis(.hidden).frame(height: 35)
                }
                if AppSettings.shared.showResidualChart {
                    Label("速度残差 (m/s)", systemImage: "waveform.path.ecg").font(.caption).foregroundColor(.gray)
                    Chart {
                        if engine.chartPoints.isEmpty { AreaMark(x: .value("Time", 0), y: .value("Res", 0)).foregroundStyle(.clear) }
                        ForEach(engine.chartPoints) { point in AreaMark(x: .value("Time", point.timestamp - firstTime), y: .value("Res", point.residual)).foregroundStyle(.orange.opacity(0.4)) }
                    }.chartXAxis(.hidden).frame(height: 30)
                    
                    Label("加速度残差 (m/s²)", systemImage: "bolt.horizontal.fill").font(.caption).foregroundColor(.gray)
                    Chart {
                        if engine.chartPoints.isEmpty { LineMark(x: .value("Time", 0), y: .value("AccRes", 0)).foregroundStyle(.clear) }
                        ForEach(engine.chartPoints) { point in LineMark(x: .value("Time", point.timestamp - firstTime), y: .value("AccRes", point.accResidual ?? 0)).foregroundStyle(.purple) }
                    }.chartXAxis(.hidden).frame(height: 30)
                }
            }.padding()
        }
    }
}
