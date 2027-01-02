import CoreMotion
import SwiftUI
import UIKit
import Charts
import Photos

struct InspectorBackground: View {
    var body: some View {
        Color.rayBackground.ignoresSafeArea()
    }
}

extension View {
    func inspectorStyle() -> some View {
        scrollContentBackground(.hidden).background(InspectorBackground()).tint(Color.rayAccent)
    }
}

/// UIKit owns the thumb while a touch/VoiceOver adjustment is in flight.
/// Sensor-driven SwiftUI redraws must not write an older saved value into it.
private struct TrackingInspectorSlider: UIViewRepresentable {
    let value:Double
    let range:ClosedRange<Double>
    let step:Double
    let digits:Int
    let unit:String
    let label:String
    let identifier:String
    let began:()->Void
    let changed:(Double)->Void
    let ended:(Double)->Void

    final class Coordinator:NSObject {
        var owner:TrackingInspectorSlider
        var touching=false
        var lastCommitted:Double?
        init(_ owner:TrackingInspectorSlider) { self.owner=owner }
        private func current(_ slider:UISlider)->Double {
            let base=owner.range.lowerBound
            return min(owner.range.upperBound,max(base,base+((Double(slider.value)-base)/owner.step).rounded()*owner.step))
        }
        @objc func begin(_ slider:UISlider) { touching=true;lastCommitted=nil;owner.began() }
        @objc func change(_ slider:UISlider) {
            let v=current(slider)
            slider.accessibilityValue=String(format:"%.\(owner.digits)f",v)+owner.unit
            if touching || slider.isTracking { owner.changed(v) }
            else { lastCommitted=v;owner.ended(v) } // VoiceOver & keyboard
        }
        @objc func end(_ slider:UISlider) {
            let v=current(slider);touching=false;lastCommitted=v
            slider.setValue(Float(v),animated:false)
            slider.accessibilityValue=String(format:"%.\(owner.digits)f",v)+owner.unit
            owner.ended(v)
        }
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeUIView(context:Context)->UISlider {
        let s=UISlider()
        s.isContinuous=true
        s.minimumValue=Float(range.lowerBound);s.maximumValue=Float(range.upperBound)
        s.setValue(Float(value),animated:false)
        s.accessibilityIdentifier=identifier;s.accessibilityLabel=label
        s.addTarget(context.coordinator,action:#selector(Coordinator.begin(_:)),for:.touchDown)
        s.addTarget(context.coordinator,action:#selector(Coordinator.change(_:)),for:.valueChanged)
        s.addTarget(context.coordinator,action:#selector(Coordinator.end(_:)),for:[.touchUpInside,.touchUpOutside,.touchCancel])
        return s
    }
    func updateUIView(_ s:UISlider,context:Context) {
        let core=context.coordinator;core.owner=self
        guard !core.touching,!s.isTracking else { return }
        // A queued SwiftUI render from the last drag can still carry its older
        // value before the AppStorage commit is observed. Read back the commit.
        if let awaiting=core.lastCommitted {
            guard abs(awaiting-value) < max(1e-7,step/3) else { return }
            core.lastCommitted=nil
        }
        if abs(Double(s.value)-value)>step/3 { s.setValue(Float(value),animated:false) }
        s.accessibilityValue=String(format:"%.\(digits)f",value)+unit;s.accessibilityLabel=label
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
                Label(L(title),systemImage:symbol).font(.subheadline)
                Spacer()
                Text(text).font(.subheadline.monospacedDigit().weight(.medium)).foregroundStyle(Color.rayAccent)
            }
            if identifier == "alignment.yaw" {
                TrackingInspectorSlider(value:displayed,range:range,step:step,digits:digits,unit:unit,label:L(title),
                    identifier:"alignment.yaw",began:{ editing=true;editingChanged(true) },changed:{ draft=$0 },
                    ended:{ final in
                        value=final;draft=nil;preview?(nil)
                        if editing { editing=false;editingChanged(false) }
                    }).frame(maxWidth:.infinity,minHeight:44)
            } else {
            Slider(value:Binding(get:{ displayed },set:{ draft = $0 }),in:range,step:step,onEditingChanged:{ active in
                if active {
                    editing = true
                    if draft == nil { draft = displayed }
                    editingChanged(true)
                } else { finish() }
            })
            .accessibilityLabel(L(title)).accessibilityValue(text).accessibilityIdentifier(identifier ?? title)
            }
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
            Text(L(title)).font(.subheadline)
            Spacer()
            TextField(L(title),text:Binding(get:{ draft ?? String(value) },set:{ draft = $0 }))
                .keyboardType(.numbersAndPunctuation).submitLabel(.done)
                .focused($focused).multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit()).frame(minWidth:76,maxWidth:130)
                .foregroundStyle(draft != nil && parsed == nil ? Color.rayWarm : Color.rayAccent)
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

struct TravelPicker: View {
    @ObservedObject var engine: SensorFusionEngine

    private var automatic: String {
        let detail: String
        switch engine.detectedTravel {
        case .pending: return L("自动")
        case .stationary: detail = L("静止")
        case .walking: detail = L("步行")
        case .running: detail = L("跑步")
        case .cycling: detail = L("骑行")
        case .riding: detail = L("乘车")
        }
        return L("自动")+" · "+detail
    }

    var body: some View {
        Picker(selection:Binding(get:{ engine.travelMode },set:{ engine.setTravelMode($0) })) {
            Text(automatic).tag(TravelMode.automatic)
            Text("步行").tag(TravelMode.pedestrian)
            Text("乘车").tag(TravelMode.vehicle)
        } label: { Label("出行方式",systemImage:"figure.walk") }
        .accessibilityIdentifier("navigation.travel")
    }
}

struct NavigationControls: View {
    @ObservedObject var engine: SensorFusionEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage("coreNavMode") private var mode: CoreNavMode = .fusion
    @AppStorage("enableBackgroundRecording") private var background = true
    @AppStorage("enableZUPT") private var zupt = true
    @AppStorage("enableAutoAlignment") private var alignment = true
    @AppStorage("vehicleMounted") private var mounted = false
    @AppStorage("liveNavigationEnabled") private var live = true

    private func option(_ choice: CoreNavMode, title: String, icon: String, id: String) -> some View {
        let selected = (engine.returnCameraOverride ? CoreNavMode.fusion : mode) == choice
        return Button {
            if !selected || (choice == .fusion && !engine.cameraActive) {
                mode = choice
                engine.switchNavMode(to:choice)
            }
        } label: {
            Label(L(title),systemImage:selected ? "checkmark" : icon)
                .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.74)
                .frame(maxWidth:.infinity,minHeight:36)
                .foregroundStyle(selected ? Color.white : Color.rayMuted)
        }.buttonStyle(.glassProminent)
            .tint(selected ? Color.raySelection : Color.rayInset)
            .accessibilityIdentifier(id+(selected ? ".selected" : ".option"))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("导航模式") {
                    HStack(spacing:10) {
                        option(.fusion,title:"视觉融合",icon:"camera",id:"navigation.fusion")
                        option(.pureIMU,title:"无相机导航",icon:"location",id:"navigation.inertial")
                    }.listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
                }.listRowBackground(Color.clear)
                Section {
                    Toggle(isOn:Binding(get:{ background },set:{ next in
                        background = next
                        engine.setBackgroundEnabled(next)
                    })) { Label("后台记录",systemImage:"clock") }.accessibilityIdentifier("navigation.background")
                    TravelPicker(engine:engine)
                    if engine.transit || (engine.travelMode == .automatic && engine.detectedTravel == .riding) {
                        Toggle(isOn:$mounted) { Label("手机固定于车载支架",systemImage:"car") }
                    }
                    Toggle(isOn:$alignment) { Label("航向校正",systemImage:"location.north.line") }
                    Toggle(isOn:$zupt) { Label("零速修正 · ZUPT",systemImage:"pause.circle") }
                    Toggle(isOn:$live) { Label("实时活动与灵动岛",systemImage:"rectangle") }
                        .onChange(of:live) { _,enabled in engine.setActivityEnabled(enabled) }
                }.listRowBackground(Color.rayCard)
                Section {
                    NavigationLink { FilterSettings() } label: { Label("融合与校正",systemImage:"slider.horizontal.3") }
                    NavigationLink { RecordingSettings(engine:engine) } label: { Label("采样与存储",systemImage:"archivebox") }
                    NavigationLink { DisplaySettings(engine:engine) } label: { Label("显示与实时活动",systemImage:"rectangle") }
                    NavigationLink { HardwareSettings(engine:engine) } label: { Label("性能与渲染",systemImage:"bolt") }
                }.listRowBackground(Color.rayCard)
            }.inspectorStyle()
                .onChange(of:alignment) { _,_ in engine.changeSensors() }
                .onChange(of:mounted) { _,_ in engine.changeSensors() }
                .onChange(of:zupt) { _,_ in engine.changeSensors() }
                .navigationTitle("导航设置").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("完成") { dismiss() }.accessibilityIdentifier("navigation.done")
                    }
                }
        }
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
            List {
                Section {
                    navigation.listRowInsets(EdgeInsets(top:16,leading:16,bottom:16,trailing:16))
                }.listRowBackground(Color.rayCard)
                Section {
                    NavigationLink { PhonePrivacyView(engine:engine) } label: {
                        Label("权限与系统能力",systemImage:"hand.raised")
                    }.accessibilityIdentifier("settings.privacy")
                    NavigationLink { RecordingSettings(engine:engine) } label: {
                        Label("采样与存储",systemImage:"archivebox")
                    }
                    NavigationLink { FilterSettings() } label: {
                        Label("融合与校正",systemImage:"slider.horizontal.3")
                    }
                    NavigationLink { DisplaySettings(engine:engine) } label: {
                        Label("显示与实时活动",systemImage:"rectangle")
                    }
                    NavigationLink { HardwareSettings(engine:engine) } label: {
                        Label("性能与渲染",systemImage:"bolt")
                    }
                }.listRowBackground(Color.rayCard)
                Section {
                    NavigationLink { DebugPanelView(engine:engine) } label: {
                        Label("传感器",systemImage:"waveform.path")
                    }
                    NavigationLink { DebugPanelView(engine:engine,initialTab:1) } label: {
                        Label("模型",systemImage:"chart.bar")
                    }
                    NavigationLink { DiagnosticsView() } label: {
                        Label("诊断日志",systemImage:"doc.text")
                    }
                }.listRowBackground(Color.rayCard)
            }
            .listStyle(.insetGrouped).listSectionSpacing(18)
            .environment(\.defaultMinListRowHeight,52)
            .inspectorStyle()
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) {
                    NavigationLink {
                        Form { AboutSettings() }.inspectorStyle()
                            .navigationTitle("关于与支持").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("关于与支持",systemImage:"info.circle")
                    }.accessibilityLabel("关于与支持")
                }
            }
            .sheet(isPresented:$calibration) { CalibrationView().environmentObject(engine) }
            .sheet(isPresented:$alignment) { SpatialCalibrationLabView().environmentObject(engine) }
        }
    }

    private var navigation: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("导航模式").font(.headline)
                Spacer()
                if recording {
                    Label("记录中",systemImage:"record.circle").foregroundStyle(Color.rayAccent).font(.caption)
                }
            }
            Picker("导航模式",selection:Binding(get:{ engine.returnCameraOverride ? CoreNavMode.fusion : mode },set:{ next in
                mode = next
                engine.switchNavMode(to:next)
            })) {
                Text("视觉融合").tag(CoreNavMode.fusion)
                Text("无相机导航").tag(CoreNavMode.pureIMU)
            }.pickerStyle(.segmented)
            Toggle(isOn:$background) {
                Text("后台记录").font(.body)
            }.onChange(of:background) { _,enabled in engine.setBackgroundEnabled(enabled) }
            Divider()
            HStack(spacing:10) {
                Button { calibration = true } label: {
                    Label("零偏校准",systemImage:"scope").frame(maxWidth:.infinity,minHeight:30).foregroundStyle(Color.rayInk)
                }.buttonStyle(.glassProminent).tint(Color.rayInset).disabled(recording)
                Button { alignment = true } label: {
                    Label("空间对齐",systemImage:"rotate.right").frame(maxWidth:.infinity,minHeight:30).foregroundStyle(Color.rayInk)
                }.rayPrimary().accessibilityIdentifier("settings.alignment")
            }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.76)
                .controlSize(.regular)
        }
    }
}

private struct FilterSettings: View {
    @AppStorage("vehicleMounted") private var vehicleMounted = false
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
                Toggle(isOn:$learning) { Label("在线学习零偏",systemImage:"plusminus") }
            }.listRowBackground(Color.rayCard)
            Section {
                Toggle(isOn:$vehicleMounted) { Label("手机固定于车载支架",systemImage:"car.fill") }
            }.listRowBackground(Color.rayCard)
            Section {
                Toggle(isOn:$zupt) { Label("零速修正 · ZUPT",systemImage:"pause.circle") }
                ScalarInput(title:"加速度阈值",unit:"g",value:$acceleration)
                ScalarInput(title:"角速度阈值",unit:"rad/s",value:$angularRate)
            }.listRowBackground(Color.rayCard)
            Section("速度阻尼") {
                InspectorSlider(title:"东向 · X",symbol:"arrow.left.and.right",value:$dampingX,range:0...1,step:0.001,digits:3)
                InspectorSlider(title:"北向 · Y",symbol:"arrow.up.and.down",value:$dampingY,range:0...1,step:0.001,digits:3)
            }.listRowBackground(Color.rayCard)
            Section("静态零偏") {
                ScalarInput(title:"东向 · X",unit:"m/s²",value:$x,signed:true)
                ScalarInput(title:"北向 · Y",unit:"m/s²",value:$y,signed:true)
                ScalarInput(title:"垂直 · Z",unit:"m/s²",value:$z,signed:true)
            }.listRowBackground(Color.rayCard)
            Section("残余零偏") {
                ScalarInput(title:"东向 · X",unit:"m/s²",value:$residualX,signed:true)
                ScalarInput(title:"北向 · Y",unit:"m/s²",value:$residualY,signed:true)
            }.listRowBackground(Color.rayCard)
        }.inspectorStyle().scrollDismissesKeyboard(.interactively)
            .navigationTitle("融合与校正").navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecordingSettings: View {
    let engine: SensorFusionEngine
    @AppStorage("recordingMode") private var mode: RecordingMode = .time
    @AppStorage("recordIntervalTime") private var time = 0.0
    @AppStorage("recordIntervalSpace") private var distance = 0.0
    @AppStorage("storageFormat") private var format: StorageFormat = .sqlite
    @AppStorage("enableBackgroundRecording") private var background = true
    @AppStorage("accelerometerBackup") private var backup = false
    @AppStorage("recordGNSS") private var gnss = true
    @AppStorage("recordBarometer") private var pressure = true
    @AppStorage("recordAcceleration") private var motion = true
    @AppStorage("recordNearbyBeacons") private var beacons = false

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
            } footer: {
                Text("间隔为 0 时记录全部运动样本。格式下次生效。")
            }.listRowBackground(Color.rayCard)
            if CMSensorRecorder.isAccelerometerRecordingAvailable() {
                Section {
                    Toggle(isOn:$backup) { Label("后台加速度备份",systemImage:"waveform.path") }
                        .disabled(!background)
                } footer: {
                    Text(L(background ? "后台采集最长 30 分钟，停止导航后仍可能继续。" : "请先开启后台记录。"))
                }.listRowBackground(Color.rayCard)
            }
            Section("传感器记录") {
                Toggle(isOn:$beacons) { Label("前台记录附近蓝牙信标",systemImage:"antenna.radiowaves.left.and.right") }
                    .onChange(of:beacons) { _,_ in engine.configureBeaconObservation() }
                Toggle(isOn:Binding(get:{ gnss },set:{ gnss = $0; engine.changeSensors() })) {
                    Label("GNSS 辅助与记录",systemImage:"location")
                }
                Toggle(isOn:Binding(get:{ pressure },set:{ pressure = $0; engine.changeSensors() })) {
                    Label("气压辅助与记录",systemImage:"arrow.up.and.down")
                }
                Toggle(isOn:Binding(get:{ motion },set:{ motion = $0; engine.changeSensors() })) {
                    Label("三轴加速度与角速度",systemImage:"waveform.path")
                }
            }.listRowBackground(Color.rayCard)
        }.inspectorStyle().scrollDismissesKeyboard(.interactively)
            .navigationTitle("采样与存储").navigationBarTitleDisplayMode(.inline)
    }
}

struct DisplaySettings: View {
    @AppStorage("tripOverviewVisible") private var tripOverview = false
    @AppStorage("slamMemorySeconds") private var slam = 20.0
    @AppStorage("cloudMemorySeconds") private var cloud = 20.0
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
                TripSystemPlayerButton()
                Toggle(isOn:$liveEnabled) { Label("实时活动与灵动岛",systemImage:"rectangle") }
                    .onChange(of:liveEnabled) { _,on in engine.setActivityEnabled(on) }
                HStack(spacing:12) {
                    // The title and the native switch are separate real hit targets.
                    // A wide SwiftUI Form row must not masquerade as the switch itself.
                    Button { tripOverview.toggle() } label: {
                        Label("行程小窗",systemImage:"rectangle.inset.filled")
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.borderless).accessibilityIdentifier("settings.tripOverview.title")
                    Toggle("行程小窗",isOn:$tripOverview)
                        .toggleStyle(.switch).labelsHidden().fixedSize()
                        .accessibilityIdentifier("settings.tripOverview")
                }.accessibilityElement(children:.contain)
                Toggle(isOn:$depth) { Label("LiDAR 深度小窗",systemImage:"cube") }
                Toggle(isOn:$rotate) { Label("平面轨迹航向朝上",systemImage:"location.north.line") }
            }.listRowBackground(Color.rayCard)
            Section("场景记忆") {
                InspectorSlider(title:"SLAM 环扫",symbol:"viewfinder",value:$slam,range:10...120,
                                step:1,digits:0,unit:" s",identifier:"settings.slamMemory")
                    .onChange(of:slam) { _,value in engine.applyMemory(slam:value,cloud:cloud) }
                InspectorSlider(title:"三维点云",symbol:"cube",value:$cloud,range:10...120,
                                step:1,digits:0,unit:" s",identifier:"settings.cloudMemory")
                    .onChange(of:cloud) { _,value in engine.applyMemory(slam:slam,cloud:value) }
                TimelineView(.periodic(from:.now,by:1)) { _ in
                    let snapshot=engine.sceneDisplaySnapshot
                    LabeledContent {
                        if let snapshot,let span=snapshot.retainedSpan {
                            Text(verbatim:LF("%.0f 秒 · %lld 个点（含 %lld 个精简点）",span,Int64(snapshot.points.count),Int64(snapshot.compactCount)))
                                .monospacedDigit()
                        } else { Text("尚无记录") }
                    } label: { Label("本次场景显示记忆",systemImage:"cube.transparent") }
                }.accessibilityIdentifier("settings.sceneRecord")

            }.listRowBackground(Color.rayCard)
            Section("诊断曲线") {
                Toggle(isOn:$altitude) { Label("相对高度",systemImage:"mountain.2") }
                Toggle(isOn:$error) { Label("位置不确定度",systemImage:"chart.xyaxis.line") }
                if error {
                    Picker("显示范围",selection:$mode) {
                        Text("累计").tag(ErrorChartMode.cumulative)
                        Text("近 1 秒").tag(ErrorChartMode.instantaneous)
                    }.pickerStyle(.segmented)
                }
                Toggle(isOn:$residual) { Label("传感器残差",systemImage:"waveform.path") }
            }.listRowBackground(Color.rayCard)
        }.inspectorStyle().navigationTitle("显示与实时活动").navigationBarTitleDisplayMode(.inline)
    }
}

private struct HardwareSettings: View {
    let engine: SensorFusionEngine
    @AppStorage("MetalForceHudEnabled") private var hud = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @AppStorage("modelBackend") private var backend = "ane"
    @AppStorage("sceneHUD") private var sceneHUD = false

    var body: some View {
        Form {
            Section {
                Picker(selection:$backend) {
                    Text("允许 ANE / CPU").tag("ane")
                    Text("自动").tag("auto")
                    Text("CPU").tag("cpu")
                } label: { Label("Core ML",systemImage:"bolt") }
                .onChange(of:backend) { _,_ in engine.changeModelBackend() }
            } footer: {
                VStack(alignment:.leading,spacing:4) {
                    Text("Core ML 会按模型算子和设备选择执行单元；选择 ANE 不代表每个算子都在 ANE 上运行。")
                    Text("此版本后台仅在系统提供导航执行机会时使用 CPU，未启用后台神经引擎。")
                }
            }.listRowBackground(Color.rayCard)
            Section {
                Toggle(isOn:$hud) { Label("Metal Performance HUD",systemImage:"speedometer") }
                Toggle(isOn:$sceneHUD) { Label("显示三维帧率",systemImage:"cube") }
            }.listRowBackground(Color.rayCard)
        }.inspectorStyle().navigationTitle("性能与渲染").navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutSettings: View {
    @Environment(\.openURL) private var openURL
    @State private var updateStatus = L("检查更新")
    @State private var checked = false

    var body: some View {
        Section {
            HStack(spacing:12) {
                Image("RaysecBrand").resizable().scaledToFit().frame(width:48,height:48)
                    .clipShape(.rect(cornerRadius:12)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text("IMUNavigator").font(.headline)
                    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
                    Text(LF("版本 %@ · 构建 %@",version,build)).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical,4)
            Button {
                if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                HStack {
                    Label("应用语言",systemImage:"globe")
                    Spacer()
                    let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
                    Text(verbatim:chinese ? "简体中文" : "English").foregroundStyle(.secondary)
                    Image(systemName:"arrow.up.right").font(.caption).accessibilityHidden(true)
                }
            }
            Button { checkForUpdates(manual:true) } label: {
                Label(updateStatus,systemImage:"arrow.clockwise")
            }.onAppear {
                if !checked { checked = true; checkForUpdates() }
            }
            Link(destination:URL(string:"https://github.com/raycsec/IMUNavigator")!) {
                Label("GitHub 仓库",systemImage:"curlybraces")
            }
            Link(destination:URL(string:"https://github.com/raycsec/IMUNavigator/issues")!) {
                Label("提交反馈",systemImage:"bubble.left")
            }
            NavigationLink { SponsorView() } label: {
                Label("支持开发者",systemImage:"heart.fill")
            }
        }.listRowBackground(Color.rayCard)
    }

    private func checkForUpdates(manual: Bool = false) {
        if manual { updateStatus = L("检查中…") }
        Task {
            do {
                let url = URL(string:"https://api.github.com/repos/raycsec/IMUNavigator/releases/latest")!
                let (data,_) = try await URLSession.shared.data(from:url)
                struct Release: Decodable { let tag_name: String }
                let tag = try JSONDecoder().decode(Release.self,from:data).tag_name
                let version = tag.drop(while:{ !$0.isNumber }).prefix(while:{ $0.isNumber || $0 == "." })
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                if String(version).compare(current,options:.numeric) == .orderedDescending {
                    updateStatus = LF("新版本 %@",tag)
                } else if manual { updateStatus = L("已是最新版本") }
            } catch {
                if manual { updateStatus = L("检查失败，轻点重试") }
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
                    status = L("请在系统设置中允许添加照片")
                    return
                }
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAsset(from:image)
                    }
                    status = L("赞赏码已保存到相册")
                } catch { status = L("保存失败，请检查相册权限") }
            }
        } label: {
            Label("保存赞赏码",systemImage:"square.and.arrow.down")
        }
    }
}


struct DebugPanelView: View {
    @State private var request = UUID()
    let engine: SensorFusionEngine
    @State private var tab: Int

    init(engine:SensorFusionEngine,initialTab:Int = 0) {
        self.engine = engine
        _tab = State(initialValue:initialTab)
    }

    var body: some View {
        VStack(spacing:8) {
            Picker("诊断内容",selection:$tab) {
                Text("概览").tag(3)
                Text("传感器").tag(0)
                Text("模型").tag(1)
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
        .background(InspectorBackground()).tint(Color.rayAccent)
        .onAppear { engine.previewMotion(request,active:true) }
        .onDisappear { engine.previewMotion(request,active:false) }
        .navigationTitle("实时监测").navigationBarTitleDisplayMode(.inline)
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
            Label(L(title),systemImage:icon).foregroundStyle(Color.rayAccent).font(.subheadline.weight(.semibold))
            content
        }
        .padding(16).frame(maxWidth:.infinity,alignment:.leading)
        .rayPanel()
    }
}

private struct NavigationInspector: View {
    let engine: SensorFusionEngine
    let point: TrackingPoint?
    let samples: [TrackingPoint]
    @AppStorage("recordGNSS") private var gnss = true

    var body: some View {
        if engine.isRecording {
            let reading = engine.displayedSpeed(at:ProcessInfo.processInfo.systemUptime)
            InstrumentCard(title:"地速观测",icon:"speedometer") {
                LabeledContent("速度",value:NavigationReadout.decimal(reading.speed).map {
                    (reading.source.estimated ? "≈" : "")+$0+" m/s"
                } ?? L(reading.source.rawValue))
                LabeledContent("测速依据",value:L(reading.source.rawValue))
                if reading.speed == nil {
                    Text("手机在车内不动，不能单独证明车辆已停。缺少可靠地速时不显示零速。")
                        .foregroundStyle(.secondary).font(.footnote)
                }
            }.font(.subheadline.monospacedDigit())
        }
        if let p = point {
            let angle = NavigationReadout.normalized(p.heading+(engine.geoReference?.sessionYaw ?? 0)*180 / .pi)
            VStack(spacing:16) {
                InstrumentCard(title:"定位解算",icon:"scope") {
                    LabeledContent("融合来源",value:engine.isRecording ? engine.navState : p.source.rawValue)
                    LabeledContent("当前位置 · m",value:String(format:"%.2f, %.2f, %.2f",p.x,p.y,p.z))
                    LabeledContent("距起点",value:NavigationReadout.range(p.distanceFromStart))
                    LabeledContent("航向",value:String(format:"%.1f°",angle))
                    LabeledContent("零速修正",value:L(p.isZUPTActive ? "已触发" : "未触发"))
                    if gnss {
                        let quality = p.gnssAccuracy.map { String(format:"±%.1f m",$0) } ?? L("暂无定位")
                        LabeledContent("GNSS 水平精度",value:quality)
                        LabeledContent("地理参照",value:L(engine.geoReference.map { $0.aligned ? "位置与方向" : "仅位置" } ?? "未绑定"))
                    }
                    if engine.cameraActive { LabeledContent("场景深度",value:engine.depthLabel) }
                }.font(.subheadline.monospacedDigit())
                if !samples.isEmpty { NavigationCharts(points:samples) }
            }
        } else {
            ContentUnavailableView("尚未记录",systemImage:"location.north.line")
        }
    }
}

private struct SensorSnapshot: View {
    let debug: SystemDebugState
    var body: some View {
        VStack(spacing:16) {
            InstrumentCard(title:"采集状态",icon:"waveform.path") {
                LabeledContent("IMU 实测频率",value:String(format:"%.1f Hz",debug.imuFPS))
                LabeledContent("视觉跟踪",value:debug.arkitState)
                LabeledContent("磁航向",value:debug.compassHeading < 0 ? "—" : String(format:"%.1f°",debug.compassHeading))
                LabeledContent("气压相对高度",value:String(format:"%.2f m",debug.baroAlt))
            }
            InstrumentCard(title:"动态对齐",icon:"scope") {
                let offset = debug.alignmentConfidence>0 ? String(format:"%+.1f ms",debug.alignmentOffset) : "—"
                LabeledContent("相机时差",value:offset)
                LabeledContent("时差可信度",value:String(format:"%.0f%%",100*debug.alignmentConfidence))
                LabeledContent("航向残差",value:debug.alignmentResidual.map { String(format:"%+.1f°",$0) } ?? "—")
                LabeledContent("步行方向可信度",value:String(format:"%.0f%%",100*debug.walkingConfidence))
                if debug.vehicleUncertainty>0 {
                    LabeledContent("车载推算不确定度",value:String(format:"%.1f m",debug.vehicleUncertainty))
                }
            }
            InstrumentCard(title:"三轴观测",icon:"rotate.right") {
                vector("视觉位置 · m",debug.arkitPos)
                vector("世界系加速度 · m/s²",debug.rawAcc)
                vector("校正加速度 · m/s²",debug.correctedAcc)
                vector("设备角速度 · rad/s",debug.rawGyro)
            }
        }.monospacedDigit()
    }

    private func vector(_ name:String,_ sample:Vector) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(L(name)).font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    HStack(spacing:4) {
                        Text(["X","Y","Z"][i]).foregroundStyle(Color.rayAccent)
                        Text(String(format:"%.3f",sample[i]))
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

private struct ModelInspector: View {
    @ObservedObject var engine: SensorFusionEngine
    @State private var observation = UUID()

    private func model(_ name: String, count: Int, prediction: SIMD2<Double>?, status: String, reason: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Text(LF("已推理 %lld 次",Int64(count))).font(.caption.weight(.medium)).foregroundStyle(Color.rayAccent)
            }
            HStack {
                Text(status).foregroundStyle(Color.rayMuted)
                Spacer()
                Text(prediction.map { String(format:"%.3f m/s",hypot($0.x,$0.y)) } ?? "—")
                    .monospacedDigit()
            }.font(.subheadline)
            if engine.isRecording {
                let receipt = name == "RoNIN" ? engine.debugState.shortEvidence : engine.debugState.sequenceEvidence
                Text(LF("有效 %lld · 候选 %lld · 已采用 %lld",Int64(receipt.fresh),Int64(receipt.eligible),Int64(receipt.adopted)))
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.rayMuted)
                Text(LF("后台输出 %lld · 后台采用 %lld",Int64(receipt.backgroundEmitted),Int64(receipt.backgroundAdopted)))
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.rayMuted)
                let duration = name == "RoNIN" ? engine.debugState.shortApplied : engine.debugState.sequenceApplied
                Text(LF("参与融合 %.1f 秒",duration)).font(.caption.monospacedDigit())
                    .foregroundStyle(duration>0 ? Color.rayAccent : Color.rayMuted)
            }
            if reason != status && (engine.isRecording || reason != L("仅诊断，不参与融合")) {
                Text(reason).font(.caption).foregroundStyle(Color.rayMuted)
            }
        }
    }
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
                InstrumentCard(title:"模型运行",icon:"chart.bar") {
                    VStack(alignment:.leading,spacing:9) {
                        LabeledContent("模型调度",value:L(debug.modelContext.rawValue))
                        LabeledContent("IMU 实测频率",value:String(format:"%.1f Hz",debug.imuFPS))
                        LabeledContent("合计推理频率",value:String(format:"%.1f Hz",debug.mlFPS))
                        if engine.isRecording {
                            LabeledContent("导航采用",value:engine.activeEngine)
                        } else {
                            Text("仅诊断，不参与融合").foregroundStyle(Color.rayMuted)
                        }
                    }.font(.subheadline.monospacedDigit())
                    Divider()
                    model("TartanIMU",count:debug.sequenceCount,prediction:debug.sequencePrediction,
                          status:debug.recurrentStatus,reason:debug.sequenceReason)
                    Divider()
                    model("RoNIN",count:debug.shortCount,prediction:debug.shortPrediction,
                          status:debug.mlStatus,reason:debug.shortReason)
                    if engine.isRecording {
                        Divider()
                        LabeledContent("速度 RMSE · T / R",value:debug.selectorStatus)
                            .font(.caption.monospacedDigit())
                    }
                }
            }
            if engine.isRecording {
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
                                Label(L(signal.rawValue),systemImage:enabled.contains(signal) ? "checkmark.circle.fill" : "circle")
                                    .font(.caption.weight(.medium)).foregroundStyle(enabled.contains(signal) ? Color.rayAccent : .secondary)
                                    .frame(maxWidth:.infinity,minHeight:30)
                            }.buttonStyle(.glass).controlSize(.small)
                        }
                    }
                    SignalPlot(engine:engine,signals:Signal.allCases.filter { $0.group == group && enabled.contains($0) },
                               window:limited ? window : 300,height:CGFloat(height),paused:dragging)
                    Picker("曲线高度",selection:$height) {
                        Text("紧凑").tag(100)
                        Text("标准").tag(160)
                        Text("展开").tag(260)
                    }.pickerStyle(.segmented)
                    Toggle("时间窗口",isOn:$limited).font(.subheadline)
                    if limited {
                        InspectorSlider(title:"最近",symbol:"clock",value:$window,range:1...300,step:1,digits:0,unit:" s",editingChanged:{ dragging = $0 })
                    }
                }
            }
        }
        .onAppear { engine.previewModels(observation,active:true) }
        .onDisappear { engine.previewModels(observation,active:false) }
    }
}

private enum Signal: String,CaseIterable,Identifiable {
    case x = "X 加速", y = "Y 加速", speed = "速度", resX = "X 残差", resY = "Y 残差"
    var id: String { rawValue }
    var group: Int { self == .resX || self == .resY ? 1 : 0 }
    var unit: String { self == .x || self == .y ? "g" : "m/s" }
    var color: Color {
        switch self {
        case .x,.resX: return Color.rayAccent
        case .y,.resY: return Color(red:0.52,green:0.64,blue:0.78)
        case .speed: return .white
        }
    }
    var stroke: StrokeStyle {
        switch self {
        case .x,.resX: return StrokeStyle(lineWidth:2)
        case .y,.resY: return StrokeStyle(lineWidth:2,dash:[6,3])
        case .speed: return StrokeStyle(lineWidth:1.5,dash:[2,3])
        }
    }
    func value(_ p: TrackingPoint) -> Double? {
        switch self {
        case .x: return p.acceleration?.x
        case .y: return p.acceleration?.y
        case .speed: return p.recordedSpeed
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
        let segment: Int
    }
    let signal: Signal
    let samples: [Sample]
    // A gap at the right edge must not turn the last plotted value into the
    // latest sample. The mean is still computed from the available observations.
    let latest: Double?
    let mean: Double
    var id: String { signal.id }

    init?(_ signal:Signal,points:ArraySlice<TrackingPoint>,now:Double) {
        self.signal = signal
        var total = 0.0
        var count = 0
        var reduced = [Sample]()
        let step = max(1,(points.count+179)/180)
        var segment = 0
        var gap = true
        for (i,p) in points.enumerated() {
            guard let value = signal.value(p),value.isFinite else { gap = true; continue }
            let first = gap || p.startsNewSegment
            if first { segment += 1 }
            gap = false
            total += value
            count += 1
            if first || i%step == 0 || i == points.count-1 {
                reduced.append(Sample(id:p.id,time:p.timestamp-now,value:value,segment:segment))
            }
        }
        guard !reduced.isEmpty else { return nil }
        samples = reduced
        latest = points.last.flatMap(signal.value).flatMap { $0.isFinite ? $0 : nil }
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
                Text(L(signals.isEmpty ? "请选择曲线" : "等待采样")).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,minHeight:height)
            } else {
                let timeLabel = L("相对时间")
                let valueLabel = L("数值")
                let seriesLabel = L("信号")
                Chart {
                    ForEach(series) { line in
                        let label = L(line.id)
                        ForEach(line.samples) { sample in
                            LineMark(x:.value(timeLabel,sample.time),y:.value(valueLabel,sample.value),series:.value(seriesLabel,label+String(sample.segment)))
                                .foregroundStyle(line.signal.color).lineStyle(line.signal.stroke)
                        }
                        RuleMark(y:.value(L("均值"),line.mean))
                            .foregroundStyle(line.signal.color.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth:0.8,dash:[1,4]))
                    }
                }.frame(height:height).chartXAxisLabel(L("秒"))
                ForEach(series) { line in
                    HStack {
                        Text(L(line.id)).foregroundStyle(line.signal.color)
                        Spacer()
                        Text(L("末次样本")+" "+(line.latest.map { String(format:"%.3f",$0) } ?? "—"))
                        Text(LF("均值 %.3f %@",line.mean,line.signal.unit)).foregroundStyle(.secondary)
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
