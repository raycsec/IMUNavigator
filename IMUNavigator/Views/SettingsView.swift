import CoreMotion
import SwiftUI
import UIKit
import Charts
import Photos

struct InspectorBackground: View {
    var body: some View {
        LinearGradient(colors:[Color(red:0.05,green:0.17,blue:0.19),Color(red:0.025,green:0.06,blue:0.09),.black],
                       startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
    }
}

extension View {
    func inspectorStyle() -> some View {
        scrollContentBackground(.hidden).background(InspectorBackground()).tint(.mint)
    }
}

struct InspectorSlider: View {
    let title: String
    let symbol: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let digits: Int
    var unit = ""
    var identifier: String? = nil
    var preview: ((Double?) -> Void)? = nil
    var editingChanged: (Bool) -> Void = { _ in }
    @State private var draft: Double?
    @State private var editing = false
    @Environment(\.scenePhase) private var phase

    private var displayed: Double { min(range.upperBound,max(range.lowerBound,draft ?? value)) }
    private var text: String { String(format:"%.\(digits)f",displayed)+unit }

    var body: some View {
        VStack(spacing:6) {
            HStack {
                Label(title,systemImage:symbol).font(.subheadline)
                Spacer()
                Text(text).font(.subheadline.monospacedDigit().weight(.medium)).foregroundStyle(.mint)
            }
            Slider(value:Binding(get:{ displayed },set:{ draft = $0 }),in:range,step:step,onEditingChanged:{ active in
                if active {
                    editing = true
                    if draft == nil { draft = displayed }
                    editingChanged(true)
                } else { finish() }
            })
            .accessibilityLabel(title).accessibilityValue(text).accessibilityIdentifier(identifier ?? title)
        }
        .padding(.vertical,4)
        .onChange(of:draft) { _,newValue in
            preview?(newValue)
            if newValue != nil && !editing { finish() }
        }
        .onChange(of:phase) { _,next in if next != .active { finish() } }
        .onDisappear { finish() }
    }

    private func finish() {
        if let draft, draft != value { value = draft }
        draft = nil
        preview?(nil)
        if editing { editing = false; editingChanged(false) }
    }
}

private struct ScalarInput: View {
    let title: String
    let unit: String
    @Binding var value: Double
    var signed = false
    @State private var draft: String?
    @FocusState private var focused: Bool

    private var parsed: Double? {
        guard let text = draft, let number = Double(text.replacingOccurrences(of:",",with:".")),
              number.isFinite, abs(number)<100000, signed || number>=0 else { return nil }
        return number
    }

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            TextField(title,text:Binding(get:{ draft ?? String(value) },set:{ draft = $0 }))
                .keyboardType(.numbersAndPunctuation).submitLabel(.done)
                .focused($focused).multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit()).frame(minWidth:76,maxWidth:130)
                .foregroundStyle(draft != nil && parsed == nil ? Color.orange : .mint)
                .onSubmit { focused = false }
                .onChange(of:focused) { _,active in if !active { commit() } }
            Text(unit).font(.caption).foregroundStyle(.secondary).frame(minWidth:42,alignment:.trailing)
        }.onDisappear { commit() }
    }

    private func commit() {
        if let parsed, parsed != value { value = parsed }
        draft = nil
    }
}

struct SettingsView: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var body: some View {
        SettingsFormContent(engine:engine, recording:engine.isRecording).equatable()
    }
}

private struct SettingsFormContent: View, Equatable {
    let engine: SensorFusionEngine
    let recording: Bool
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("enableBackgroundRecording") private var background = true
    @State private var calibration = false
    @State private var alignment = false

    static func == (lhs: Self,rhs: Self) -> Bool {
        lhs.engine === rhs.engine && lhs.recording == rhs.recording
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:20) {
                    navigation
                    shortcuts
                    VStack(spacing:0) {
                        NavigationLink { RecordingSettings() } label: {
                            preference("采样与存储","时间、距离与传感器记录","externaldrive")
                        }
                        Divider().padding(.leading,46)
                        NavigationLink { FilterSettings() } label: {
                            preference("融合与校正","视觉跟踪、零速与漂移","slider.horizontal.3")
                        }
                        Divider().padding(.leading,46)
                        NavigationLink { DisplaySettings(engine:engine) } label: {
                            preference("显示与实时活动","方向、图表与灵动岛","chart.xyaxis.line")
                        }
                        Divider().padding(.leading,46)
                        NavigationLink { HardwareSettings() } label: {
                            preference("性能与渲染","Core ML 与 Metal HUD","cpu")
                        }
                    }
                    .padding(.horizontal,16).buttonStyle(.plain)
                    .background(.thinMaterial,in:.rect(cornerRadius:22))
                    NavigationLink {
                        Form { AboutSettings() }.inspectorStyle()
                            .navigationTitle("关于与支持").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing:12) {
                            Image("RaysecBrand").resizable().scaledToFit().frame(width:36,height:36)
                                .clipShape(.rect(cornerRadius:9)).accessibilityHidden(true)
                            Text("关于与支持").font(.subheadline.weight(.medium))
                            Spacer()
                            Text("IMUNavigator").font(.caption).foregroundStyle(.secondary)
                            chevron
                        }.padding(.horizontal,16).padding(.vertical,12)
                            .background(.thinMaterial,in:.rect(cornerRadius:22))
                    }.buttonStyle(.plain)
                }.padding(.horizontal,16).padding(.vertical,12)
            }
            .background(InspectorBackground()).tint(.mint)
            .navigationTitle("设置")
            .sheet(isPresented:$calibration) { CalibrationView().environmentObject(engine) }
            .sheet(isPresented:$alignment) { SpatialCalibrationLabView().environmentObject(engine) }
        }
    }

    private var navigation: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("导航模式",systemImage:"location.north.line.fill").font(.headline)
                Spacer()
                if recording {
                    Label("记录中",systemImage:"record.circle").foregroundStyle(.mint).font(.caption)
                }
            }
            Picker("导航模式",selection:$mode) {
                Text("视觉融合").tag(CoreNavMode.fusion)
                Text("无相机导航").tag(CoreNavMode.pureIMU)
            }.pickerStyle(.segmented)
                .onChange(of:mode) { _,next in engine.switchNavMode(to:next) }
            Toggle(isOn:$background) {
                Label("后台记录",systemImage:"clock.arrow.circlepath").font(.subheadline.weight(.medium))
            }.onChange(of:background) { _,enabled in engine.setBackgroundEnabled(enabled) }
            Divider()
            HStack(spacing:10) {
                Button { calibration = true } label: {
                    Label("零偏校准",systemImage:"scope").frame(maxWidth:.infinity)
                }.disabled(recording)
                Button { alignment = true } label: {
                    Label("空间对齐",systemImage:"rotate.3d").frame(maxWidth:.infinity)
                }.accessibilityIdentifier("settings.alignment")
            }.font(.subheadline.weight(.medium)).buttonStyle(.glass).controlSize(.regular)
            if recording {
                Text("停止记录后可进行零偏校准。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(LinearGradient(colors:[Color.mint.opacity(0.18),Color.teal.opacity(0.07)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing),in:.rect(cornerRadius:24))
        .overlay { RoundedRectangle(cornerRadius:24).stroke(.mint.opacity(0.2),lineWidth:0.7) }
    }

    private var shortcuts: some View {
        GlassEffectContainer(spacing:8) {
            HStack(spacing:10) {
                NavigationLink { DebugPanelView(engine:engine) } label: {
                    tool("传感器","waveform.path.ecg",.cyan)
                }
                NavigationLink { DebugPanelView(engine:engine,initialTab:1) } label: {
                    tool("模型调试","brain.head.profile",.mint)
                }
                NavigationLink { DiagnosticsView() } label: {
                    tool("诊断日志","doc.text.magnifyingglass",.orange)
                }
            }.buttonStyle(.plain)
        }
    }

    private func tool(_ title:String,_ symbol:String,_ color:Color) -> some View {
        VStack(spacing:8) {
            Image(systemName:symbol).font(.title3).foregroundStyle(color).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth:.infinity).padding(.vertical,14)
            .glassEffect(.regular.interactive(),in:.rect(cornerRadius:20))
    }

    private var chevron: some View {
        Image(systemName:"chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func preference(_ title:String,_ caption:String,_ symbol:String) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).font(.body.weight(.medium)).foregroundStyle(.mint)
                .frame(width:34,height:34).background(.mint.opacity(0.12),in:.rect(cornerRadius:10))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.body.weight(.medium))
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            chevron
        }.padding(.vertical,12).contentShape(Rectangle())
    }
}

private struct FilterSettings: View {
    @AppStorage("manualBiasX") private var x = 0.0
    @AppStorage("manualBiasY") private var y = 0.0
    @AppStorage("manualBiasZ") private var z = 0.0
    @AppStorage("residualBiasX") private var residualX = 0.0
    @AppStorage("residualBiasY") private var residualY = 0.0
    @AppStorage("dampingX") private var dampingX = 0.5
    @AppStorage("dampingY") private var dampingY = 0.5
    @AppStorage("enableSLAMCorrection") private var correction = true
    @AppStorage("slamFilterMode") private var filter: SLAMFilterMode = .strict
    @AppStorage("enableDynamicCalibration") private var learning = false
    @AppStorage("enableZUPT") private var zupt = true
    @AppStorage("zuptThreshold") private var acceleration = 0.05
    @AppStorage("zuptGyroThreshold") private var angularRate = 0.1

    var body: some View {
        Form {
            Section("视觉跟踪") {
                Picker(selection:$filter) {
                    Text("严格").tag(SLAMFilterMode.strict)
                    Text("适中").tag(SLAMFilterMode.moderate)
                    Text("关闭").tag(SLAMFilterMode.off)
                } label: { Label("跟踪筛选",systemImage:"viewfinder") }
                Toggle(isOn:$correction) { Label("剔除视觉跳变",systemImage:"scope") }
                Toggle(isOn:$learning) { Label("在线学习零偏",systemImage:"brain.head.profile") }
            }
            Section("零速修正") {
                Toggle(isOn:$zupt) { Label("启用 ZUPT",systemImage:"pause.circle") }
                ScalarInput(title:"加速度阈值",unit:"g",value:$acceleration)
                ScalarInput(title:"角速度阈值",unit:"rad/s",value:$angularRate)
            }
            Section("速度阻尼") {
                InspectorSlider(title:"东向 · X",symbol:"arrow.left.and.right",value:$dampingX,range:0...1,step:0.001,digits:3)
                InspectorSlider(title:"北向 · Y",symbol:"arrow.up.and.down",value:$dampingY,range:0...1,step:0.001,digits:3)
            }
            Section("静态零偏") {
                ScalarInput(title:"东向 · X",unit:"m/s²",value:$x,signed:true)
                ScalarInput(title:"北向 · Y",unit:"m/s²",value:$y,signed:true)
                ScalarInput(title:"垂直 · Z",unit:"m/s²",value:$z,signed:true)
            }
            Section("残余零偏") {
                ScalarInput(title:"东向 · X",unit:"m/s²",value:$residualX,signed:true)
                ScalarInput(title:"北向 · Y",unit:"m/s²",value:$residualY,signed:true)
            }
        }.inspectorStyle().scrollDismissesKeyboard(.interactively)
            .navigationTitle("融合与校正").navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecordingSettings: View {
    @AppStorage("recordingMode") private var mode: RecordingMode = .time
    @AppStorage("recordIntervalTime") private var time = 0.0
    @AppStorage("recordIntervalSpace") private var distance = 0.0
    @AppStorage("storageFormat") private var format: StorageFormat = .sqlite
    @AppStorage("enableBackgroundRecording") private var background = true
    @AppStorage("accelerometerBackup") private var backup = false
    @AppStorage("recordGNSS") private var gnss = true
    @AppStorage("recordBarometer") private var pressure = true
    @AppStorage("recordAcceleration") private var motion = true

    var body: some View {
        Form {
            Section {
                Picker("记录方式",selection:$mode) {
                    Text("按时间").tag(RecordingMode.time)
                    Text("按距离").tag(RecordingMode.distance)
                }.pickerStyle(.segmented)
                if mode == .time {
                    ScalarInput(title:"时间间隔",unit:"s",value:$time)
                } else {
                    ScalarInput(title:"距离间隔",unit:"m",value:$distance)
                }
                Picker(selection:$format) {
                    Text("SQLite").tag(StorageFormat.sqlite)
                    Text("JSON").tag(StorageFormat.json)
                } label: { Label("文件格式",systemImage:"externaldrive") }
            } header: { Text("记录策略") } footer: {
                Text("间隔为 0 时保留每个运动样本，静止时降低写入频率。文件格式在下次记录时生效。长时间记录建议使用 SQLite。")
            }
            if CMSensorRecorder.isAccelerometerRecordingAvailable() {
                Section {
                    Toggle(isOn:$backup) { Label("后台加速度备份",systemImage:"waveform.path") }
                        .disabled(!background)
                } header: { Text("前后台接续") } footer: {
                    Text(background ? "进入后台时申请 30 分钟加速度记录，用于分析断档期间的运动强度。停止导航后系统仍可能采集到时限。" : "请先在设置首页开启后台记录。")
                }
            }
            Section("传感器记录") {
                Toggle(isOn:$gnss) { Label("GNSS 位置",systemImage:"location") }
                Toggle(isOn:$pressure) { Label("气压高度",systemImage:"barometer") }
                Toggle(isOn:$motion) { Label("三轴加速度与角速度",systemImage:"waveform.path.ecg") }
            }
        }.inspectorStyle().scrollDismissesKeyboard(.interactively)
            .navigationTitle("采样与存储").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DisplaySettings: View {
    let engine: SensorFusionEngine
    @AppStorage("liveNavigationEnabled") private var liveEnabled = true
    @AppStorage("showDepthInset") private var depth = true
    @AppStorage("autoRotateCanvas") private var rotate = true
    @AppStorage("showAltitudeChart") private var altitude = true
    @AppStorage("showErrorChart") private var error = true
    @AppStorage("errorChartMode") private var mode: ErrorChartMode = .cumulative
    @AppStorage("showResidualChart") private var residual = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn:$liveEnabled) { Label("实时活动与灵动岛",systemImage:"livephoto") }
                    .onChange(of:liveEnabled) { _,on in engine.setActivityEnabled(on) }
            } footer: {
                Text("紧凑视图显示方向与距离。展开查看状态、速度和高度，回溯时优先显示下一个目标。")
            }
            Section {
                Toggle(isOn:$depth) { Label("深度场景小窗",systemImage:"cube.transparent") }
            } header: { Text("相机预览") } footer: {
                Text("配备 LiDAR 的设备开启相机后可显示深度场景，乘车期间暂停。")
            }
            Section("平面轨迹") {
                Toggle(isOn:$rotate) { Label("航向朝上",systemImage:"location.north.line") }
            }
            Section("诊断曲线") {
                Toggle(isOn:$altitude) { Label("相对高度",systemImage:"mountain.2") }
                Toggle(isOn:$error) { Label("位置不确定度",systemImage:"chart.line.uptrend.xyaxis") }
                if error {
                    Picker("显示范围",selection:$mode) {
                        Text("累计").tag(ErrorChartMode.cumulative)
                        Text("近一秒").tag(ErrorChartMode.instantaneous)
                    }.pickerStyle(.segmented)
                }
                Toggle(isOn:$residual) { Label("传感器残差",systemImage:"waveform.path.ecg") }
            }
        }.inspectorStyle().navigationTitle("显示与实时活动").navigationBarTitleDisplayMode(.inline)
    }
}

private struct HardwareSettings: View {
    @AppStorage("MetalForceHudEnabled") private var hud = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @AppStorage("modelBackend") private var backend = "ane"
    @AppStorage("sceneHUD") private var sceneHUD = false

    var body: some View {
        Form {
            Section("推理设备") {
                Picker(selection:$backend) {
                    Text("NPU + CPU").tag("ane")
                    Text("自动").tag("auto")
                    Text("CPU").tag("cpu")
                } label: { Label("Core ML",systemImage:"cpu") }
                .onChange(of:backend) { _,_ in RoNINModelWrapper.shared.resetPolicy() }
            }
            Section("图形诊断") {
                Toggle(isOn:$hud) { Label("Metal Performance HUD",systemImage:"speedometer") }
                Toggle(isOn:$sceneHUD) { Label("三维渲染统计",systemImage:"cube") }
            }
        }.inspectorStyle().navigationTitle("性能与渲染").navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutSettings: View {
    @State private var updateStatus = "检查更新"
    @State private var checked = false

    var body: some View {
        Section("关于与支持") {
            HStack(spacing:12) {
                Image("RaysecBrand").resizable().scaledToFit().frame(width:48,height:48)
                    .clipShape(.rect(cornerRadius:12)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text("IMUNavigator").font(.headline)
                    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
                    Text("版本 \(version) · 构建 \(build)").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical,4)
            Button { checkForUpdates(manual:true) } label: {
                Label(updateStatus,systemImage:"arrow.triangle.2.circlepath")
            }.onAppear {
                if !checked { checked = true; checkForUpdates() }
            }
            Link(destination:URL(string:"https://github.com/raycsec/IMUNavigator")!) {
                Label("GitHub 仓库",systemImage:"curlybraces")
            }
            Link(destination:URL(string:"https://github.com/raycsec/IMUNavigator/issues")!) {
                Label("提交反馈",systemImage:"ladybug")
            }
            NavigationLink { SponsorView() } label: {
                Label("支持开发者",systemImage:"heart.fill")
            }
        }
    }

    private func checkForUpdates(manual: Bool = false) {
        if manual { updateStatus = "检查中…" }
        Task {
            do {
                let url = URL(string:"https://api.github.com/repos/raycsec/IMUNavigator/releases/latest")!
                let (data,_) = try await URLSession.shared.data(from:url)
                struct Release: Decodable { let tag_name: String }
                let tag = try JSONDecoder().decode(Release.self,from:data).tag_name
                let version = tag.drop(while:{ !$0.isNumber }).prefix(while:{ $0.isNumber || $0 == "." })
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                if String(version).compare(current,options:.numeric) == .orderedDescending {
                    updateStatus = "发现新版本 \(tag)"
                } else if manual { updateStatus = "已是最新版本" }
            } catch {
                if manual { updateStatus = "检查失败，轻点重试" }
            }
        }
    }
}


private struct SponsorView: View {
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                Image(systemName:"heart.circle.fill").font(.system(size:50)).foregroundStyle(.pink)
                Text("感谢您的支持").font(.title2.bold())
                Text("赞赏将用于 IMUNavigator 的开发、模型训练与维护。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let image = UIImage(named:"SponsorCode") {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:250)
                        .clipShape(.rect(cornerRadius:14))
                        .contextMenu { saveButton(image) }
                    saveButton(image).buttonStyle(.glass).disabled(busy)
                    if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
            }.padding(24).frame(maxWidth:.infinity)
        }
        .background(InspectorBackground())
        .navigationTitle("支持开发者").navigationBarTitleDisplayMode(.inline)
    }

    private func saveButton(_ image:UIImage) -> some View {
        Button {
            guard !busy else { return }
            busy = true
            Task {
                defer { busy = false }
                let permission = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
                guard permission == .authorized || permission == .limited else {
                    status = "请在系统设置中允许添加照片"
                    return
                }
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAsset(from:image)
                    }
                    status = "赞赏码已保存到相册"
                } catch { status = "保存失败，请检查相册权限" }
            }
        } label: {
            Label("保存赞赏码",systemImage:"square.and.arrow.down")
        }
    }
}


struct DebugPanelView: View {
    let engine: SensorFusionEngine
    @State private var tab: Int

    init(engine:SensorFusionEngine,initialTab:Int = 0) {
        self.engine = engine
        _tab = State(initialValue:initialTab)
    }

    var body: some View {
        VStack(spacing:8) {
            Picker("诊断内容",selection:$tab) {
                Text("导航").tag(3)
                Text("传感器").tag(0)
                Text("模型与曲线").tag(1)
                Text("事件").tag(2)
            }.pickerStyle(.segmented).padding(.horizontal)
            ScrollView {
                LazyVStack(spacing:16) {
                    if tab == 3 {
                        TimelineView(.periodic(from:.now,by:0.5)) { _ in
                            NavigationInspector(engine:engine,point:engine.currentPoint,samples:engine.chartPoints)
                        }
                    } else if tab == 0 {
                        TimelineView(.periodic(from:.now,by:0.25)) { _ in
                            SensorSnapshot(debug:engine.debugState)
                        }
                    } else if tab == 1 {
                        ModelInspector(engine:engine)
                    } else {
                        AppLogsTabView()
                    }
                }.padding()
            }
        }
        .background(InspectorBackground()).tint(.mint)
        .navigationTitle("实时调试").navigationBarTitleDisplayMode(.inline)
    }
}

struct InstrumentCard<Content: View>: View {
    let title: String
    let icon: String
    let content: Content

    init(title:String,icon:String,@ViewBuilder content:() -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label(title,systemImage:icon).foregroundStyle(.mint).font(.subheadline.weight(.semibold))
            content
        }
        .padding(16).frame(maxWidth:.infinity,alignment:.leading)
        .background(.thinMaterial,in:.rect(cornerRadius:22))
    }
}

private struct NavigationInspector: View {
    let engine: SensorFusionEngine
    let point: TrackingPoint?
    let samples: [TrackingPoint]
    @AppStorage("recordGNSS") private var gnss = true

    var body: some View {
        if let p = point {
            let angle = NavigationReadout.normalized(p.heading+(engine.geoReference?.sessionYaw ?? 0)*180 / .pi)
            VStack(spacing:16) {
                InstrumentCard(title:"定位解算",icon:"scope") {
                    LabeledContent("融合来源",value:engine.isRecording ? engine.navState : p.source.rawValue)
                    LabeledContent("当前位置 · m",value:String(format:"%.2f, %.2f, %.2f",p.x,p.y,p.z))
                    LabeledContent("距起点",value:NavigationReadout.range(p.distanceFromStart))
                    LabeledContent("航向",value:String(format:"%.1f°",angle))
                    LabeledContent("零速修正",value:p.isZUPTActive ? "静止" : "未触发")
                    if gnss {
                        let quality = p.gnssAccuracy.map { String(format:"±%.1f m",$0) } ?? "暂无定位"
                        LabeledContent("GNSS 水平精度",value:quality)
                        LabeledContent("地理参照",value:engine.geoReference.map { $0.aligned ? "位置和方向已绑定" : "仅位置已绑定" } ?? "尚未绑定")
                    }
                    if engine.cameraActive { LabeledContent("场景深度",value:engine.depthLabel) }
                }.font(.subheadline.monospacedDigit())
                if !samples.isEmpty { NavigationCharts(points:samples) }
            }
        } else {
            ContentUnavailableView("等待开始记录",systemImage:"location.north.line",
                                   description:Text("开始后可查看位置、方向与误差曲线。"))
        }
    }
}

private struct SensorSnapshot: View {
    let debug: SystemDebugState
    var body: some View {
        VStack(spacing:16) {
            InstrumentCard(title:"采集状态",icon:"waveform.path.ecg") {
                LabeledContent("IMU 实测频率",value:String(format:"%.1f Hz",debug.imuFPS))
                LabeledContent("视觉跟踪",value:debug.arkitState)
                LabeledContent("磁航向",value:debug.compassHeading < 0 ? "—" : String(format:"%.1f°",debug.compassHeading))
                LabeledContent("气压相对高度",value:String(format:"%.2f m",debug.baroAlt))
            }
            InstrumentCard(title:"三轴观测",icon:"rotate.3d") {
                vector("视觉位置 · m",debug.arkitPos)
                vector("世界系加速度 · m/s²",debug.rawAcc)
                vector("校正加速度 · m/s²",debug.correctedAcc)
                vector("设备角速度 · rad/s",debug.rawGyro)
            }
        }.monospacedDigit()
    }

    private func vector(_ name:String,_ sample:Vector) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    HStack(spacing:4) {
                        Text(["X","Y","Z"][i]).foregroundStyle(.mint)
                        Text(String(format:"%.3f",sample[i]))
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

private struct ModelInspector: View {
    let engine: SensorFusionEngine
    @State private var group = 0
    @State private var limited = true
    @State private var window = 30.0
    @State private var height = 160
    @State private var dragging = false
    @State private var enabled = Set(Signal.allCases)

    var body: some View {
        VStack(spacing:16) {
            TimelineView(.periodic(from:.now,by:0.5)) { _ in
                let debug = engine.debugState
                InstrumentCard(title:"模型决策",icon:"cpu") {
                    LabeledContent("验证误差 · T / R",value:debug.selectorStatus)
                    LabeledContent("TartanIMU",value:debug.recurrentStatus)
                    LabeledContent("RoNIN",value:debug.mlStatus)
                    LabeledContent("RoNIN 速度 · m/s",value:String(format:"%.3f, %.3f",debug.mlVelocity.x,debug.mlVelocity.y))
                    LabeledContent("合计推理频率",value:String(format:"%.1f Hz",debug.mlFPS))
                    Text("T / R 分别表示 TartanIMU 与 RoNIN。误差为视觉或定位观测验证后的速度均方根误差。")
                        .font(.caption).foregroundStyle(.secondary)
                }.font(.subheadline.monospacedDigit())
            }
            InstrumentCard(title:"实时曲线",icon:"chart.xyaxis.line") {
                Picker("观测组",selection:$group) {
                    Text("惯导与速度").tag(0)
                    Text("速度残差").tag(1)
                }.pickerStyle(.segmented)
                HStack {
                    ForEach(Signal.allCases.filter { $0.group == group }) { signal in
                        Button {
                            if enabled.contains(signal) { enabled.remove(signal) }
                            else { enabled.insert(signal) }
                        } label: {
                            Label(signal.rawValue,systemImage:enabled.contains(signal) ? "checkmark.circle.fill" : "circle")
                                .font(.caption.weight(.medium)).foregroundStyle(enabled.contains(signal) ? signal.color : .secondary)
                                .frame(maxWidth:.infinity,minHeight:30)
                        }.buttonStyle(.plain)
                    }
                }
                SignalPlot(engine:engine,signals:Signal.allCases.filter { $0.group == group && enabled.contains($0) },
                           window:limited ? window : 300,height:CGFloat(height),paused:dragging)
                Picker("曲线高度",selection:$height) {
                    Text("紧凑").tag(100)
                    Text("标准").tag(160)
                    Text("展开").tag(260)
                }.pickerStyle(.segmented)
                Toggle("限制时间窗口",isOn:$limited).font(.subheadline)
                if limited {
                    InspectorSlider(title:"最近",symbol:"clock",value:$window,range:1...300,step:1,digits:0,unit:" s",editingChanged:{ dragging = $0 })
                }
                Text("保留本页最近 5 分钟的观测。虚线代表窗口均值。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private enum Signal: String,CaseIterable,Identifiable {
    case x = "X 加速", y = "Y 加速", speed = "速度", resX = "X 残差", resY = "Y 残差"
    var id: String { rawValue }
    var group: Int { self == .resX || self == .resY ? 1 : 0 }
    var unit: String { self == .x || self == .y ? "g" : "m/s" }
    var color: Color {
        switch self {
        case .x,.resX: return .mint
        case .y,.resY: return .orange
        case .speed: return .cyan
        }
    }
    func value(_ p: TrackingPoint) -> Double? {
        switch self {
        case .x: return p.acceleration?.x
        case .y: return p.acceleration?.y
        case .speed: return p.speed
        case .resX: return p.resX
        case .resY: return p.resY
        }
    }
}

private struct SignalSeries: Identifiable {
    struct Sample: Identifiable {
        let id: Int
        let time: Double
        let value: Double
    }
    let signal: Signal
    let samples: [Sample]
    let mean: Double
    var id: String { signal.id }

    init?(_ signal:Signal,points:ArraySlice<TrackingPoint>,now:Double) {
        self.signal = signal
        var total = 0.0
        var count = 0
        var reduced = [Sample]()
        let step = max(1,(points.count+179)/180)
        for (i,p) in points.enumerated() {
            guard let value = signal.value(p),value.isFinite else { continue }
            total += value
            count += 1
            if i%step == 0 || i == points.count-1 {
                reduced.append(Sample(id:p.id,time:p.timestamp-now,value:value))
            }
        }
        guard !reduced.isEmpty else { return nil }
        samples = reduced
        mean = total/Double(count)
    }
}

private struct SignalPlot: View {
    let engine: SensorFusionEngine
    let signals: [Signal]
    let window: Double
    let height: CGFloat
    let paused: Bool
    @Environment(\.scenePhase) private var phase
    @State private var history = [TrackingPoint]()

    var body: some View {
        let now = history.last?.timestamp ?? 0
        let points = history.drop { $0.timestamp < now-window }
        let series = signals.compactMap { SignalSeries($0,points:points,now:now) }
        VStack(spacing:8) {
            if series.isEmpty {
                Text(signals.isEmpty ? "请选择曲线" : "等待可用样本").foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,minHeight:height)
            } else {
                Chart {
                    ForEach(series) { line in
                        ForEach(line.samples) { sample in
                            LineMark(x:.value("相对时间",sample.time),y:.value("数值",sample.value),series:.value("信号",line.id))
                                .foregroundStyle(line.signal.color)
                        }
                        RuleMark(y:.value("均值",line.mean))
                            .foregroundStyle(line.signal.color.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth:1,dash:[4,4]))
                    }
                }.frame(height:height).chartXAxisLabel("秒")
                ForEach(series) { line in
                    HStack {
                        Text(line.id).foregroundStyle(line.signal.color)
                        Spacer()
                        Text(String(format:"%.3f",line.samples.last?.value ?? 0))
                        Text(String(format:"均值 %.3f %@",line.mean,line.signal.unit)).foregroundStyle(.secondary)
                    }.font(.caption.monospacedDigit())
                }
            }
        }
        .task(id:paused || phase != .active) {
            guard !paused, phase == .active else { return }
            while !Task.isCancelled {
                ingest(engine.chartPoints)
                try? await Task.sleep(for:.milliseconds(330))
            }
        }
    }

    private func ingest(_ points:[TrackingPoint]) {
        guard let tail = points.last else {
            if !history.isEmpty { history.removeAll(keepingCapacity:true) }
            return
        }
        if let old = history.last {
            if old.timestamp == tail.timestamp && old.id == tail.id { return }
            if tail.id<old.id || tail.timestamp<old.timestamp { history.removeAll(keepingCapacity:true) }
        }
        let last = history.last?.timestamp ?? -Double.infinity
        history.append(contentsOf:points.filter { $0.timestamp>last })
        let minimum = tail.timestamp-300
        if let first = history.first,first.timestamp < minimum {
            history.removeFirst(history.prefix { $0.timestamp<minimum }.count)
        }
        if history.count>3600 { history.removeFirst(history.count-3600) }
    }
}

private struct AppLogsTabView: View {
    @ObservedObject var logger = AppLogger.shared
    @State private var level: LogLevel = .debug
    var body: some View {
        LazyVStack(alignment:.leading,spacing:14) {
            Picker("最低等级",selection:$level) {
                Text("全部").tag(LogLevel.debug)
                Text("信息").tag(LogLevel.info)
                Text("警告").tag(LogLevel.warning)
                Text("错误").tag(LogLevel.error)
            }.pickerStyle(.segmented)
            let entries = logger.logs.filter { $0.level >= level }
            if entries.isEmpty {
                ContentUnavailableView("暂无事件",systemImage:"text.alignleft")
            }
            ForEach(entries) { entry in
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        Text(entry.level.rawValue).foregroundStyle(entry.level.color)
                        Text(entry.timestamp.formatted(date:.omitted,time:.standard)).foregroundStyle(.secondary)
                    }.font(.caption.monospacedDigit())
                    Text(entry.message).font(.subheadline).textSelection(.enabled)
                }.contextMenu {
                    Button { UIPasteboard.general.string = entry.formattedString } label: {
                        Label("复制日志",systemImage:"doc.on.doc")
                    }
                }
                Divider()
            }
        }
    }
}
