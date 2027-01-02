import Combine
import SwiftUI
import UIKit
import AVFoundation
import AVKit
import ARKit
import CoreBluetooth
import CoreLocation
import CoreMotion
import Photos
import ActivityKit

private enum PrivacyItem: String, CaseIterable, Identifiable {
    case location, camera, activity, steps, altitude, bluetooth, photosAdd
    var id: Self { self }
    var titleKey: String {
        switch self {
        case .location: "系统定位权限"
        case .camera: "相机与 AR 显示"
        case .activity: "运动与健身活动"
        case .steps: "计步数据"
        case .altitude: "气压高度计"
        case .bluetooth: "附近蓝牙信标"
        case .photosAdd: "仅添加到照片"
        }
    }
    var symbol: String {
        switch self {
        case .location: "location"
        case .camera: "camera"
        case .activity: "figure.walk"
        case .steps: "shoeprints.fill"
        case .altitude: "arrow.up.and.down"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .photosAdd: "photo"
        }
    }
}

@MainActor
private final class PhonePrivacyStore: NSObject, ObservableObject, CLLocationManagerDelegate, CBCentralManagerDelegate {
    let location = CLLocationManager()
    private let motion = CMMotionActivityManager()
    private let steps = CMPedometer()
    private let altimeter = CMAltimeter()
    private var globalCheck = UUID()
    @Published private(set) var globalLocation: Bool?
    @Published private(set) var radioKey = "蓝牙设备状态尚未检查"
    @Published private(set) var backupKey = "系统未提供状态"
    private var central: CBCentralManager?
    private var bluetoothUnsupported = false
    private var observing: Task<Void,Never>?
    @Published private(set) var states: [PrivacyItem:PhonePrivacyState] = [:]
    @Published private(set) var precise: Bool?
    @Published private(set) var activitiesEnabled = false
    @Published private(set) var pending: PrivacyItem?
    @Published private(set) var attemptedAlways = UserDefaults.standard.bool(forKey:"privacy.fullTimeRequestAttempted")
    override init() {
        super.init()
        // Constructing the location manager + reading current statuses does not
        // begin a location session, trigger scanning, or request privacy access.
        location.delegate = self
        refresh()
    }
    private func motionState(_ value:CMAuthorizationStatus, available:Bool) -> PhonePrivacyState {
        switch value {
        case .authorized: return available ? .allowed : .unsupported
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return available ? .undecided : .unsupported
        @unknown default: return .unknown
        }
    }
    private func locationState() -> PhonePrivacyState {
        switch location.authorizationStatus {
        case .authorizedAlways: .always
        case .authorizedWhenInUse: .whileUsing
        case .notDetermined: .undecided
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unknown
        }
    }
    private func cameraState() -> PhonePrivacyState {
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: .allowed
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: AVCaptureDevice.default(for:.video) != nil ? .undecided : .unsupported
        @unknown default: .unknown
        }
    }
    private func bluetoothState() -> PhonePrivacyState {
        // Reading CBManager.authorization does not instantiate a scanning manager.
        if central?.state == .unsupported { bluetoothUnsupported = true }

        switch CBManager.authorization {
        case .allowedAlways: return .allowed
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return bluetoothUnsupported ? .unsupported : .undecided
        @unknown default: return .unknown
        }
    }
    private func photoState() -> PhonePrivacyState {
        switch PHPhotoLibrary.authorizationStatus(for:.addOnly) {
        case .authorized: .allowed
        case .limited: .limited
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .undecided
        @unknown default: .unknown
        }
    }
    func refresh() {
        let loc = PhonePrivacyState.location(locationState(),global:globalLocation)
        let next: [PrivacyItem:PhonePrivacyState] = [
            .location:loc, .camera:cameraState(),
            .activity:motionState(CMMotionActivityManager.authorizationStatus(),available:CMMotionActivityManager.isActivityAvailable()),
            .steps:motionState(CMPedometer.authorizationStatus(),available:CMPedometer.isStepCountingAvailable()),
            .altitude:motionState(CMAltimeter.authorizationStatus(),available:CMAltimeter.isRelativeAltitudeAvailable()),
            .bluetooth:bluetoothState(), .photosAdd:photoState()
        ]
        if states != next { states = next }
        if loc.locationGranted {
            switch location.accuracyAuthorization {
            case .fullAccuracy: precise = true
            case .reducedAccuracy: precise = false
            @unknown default: precise = nil
            }
        } else { precise = nil }
        backupKey = motionState(CMSensorRecorder.authorizationStatus(),available:CMSensorRecorder.isAccelerometerRecordingAvailable()).titleKey
        activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        if let pending, next[pending] != .undecided { closePending() }
        if loc == .undecided && attemptedAlways {
            UserDefaults.standard.removeObject(forKey:"privacy.fullTimeRequestAttempted"); attemptedAlways = false
        }
    }
    func refreshOnActivation() {
        refresh()
        let ticket = UUID()
        globalCheck = ticket
        Task { [weak self] in
            let available = await Task.detached(priority:.utility) { CLLocationManager.locationServicesEnabled() }.value
            guard let self, self.globalCheck == ticket else { return }
            self.globalLocation = available
            self.refresh()
        }
    }
    func checkRadio() {
        guard pending == nil, CBManager.authorization == .allowedAlways else { return }
        central = CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
    }
    func closePending() {
        observing?.cancel(); observing = nil
        if pending == .activity { motion.stopActivityUpdates() }
        if pending == .steps { steps.stopUpdates() }
        if pending == .altitude { altimeter.stopRelativeAltitudeUpdates() }
        // The permissions page never scans, discovers or records a Bluetooth identifier.
        central = nil
        pending = nil
    }
    func request(_ item:PrivacyItem) {
        refresh()
        guard pending == nil, states[item]?.action == .request else { return }
        pending = item
        switch item {
        case .location: location.requestWhenInUseAuthorization()
        case .camera:
            AVCaptureDevice.requestAccess(for:.video) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .activity:
            motion.startActivityUpdates(to:.main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .steps:
            steps.startUpdates(from:Date()) { [weak self] _,_ in
                Task { @MainActor in self?.refresh() }
            }
        case .altitude:
            altimeter.startRelativeAltitudeUpdates(to:.main) { [weak self] _,_ in
                Task { @MainActor in self?.refresh() }
            }
        case .bluetooth:
            central = CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
        case .photosAdd:
            PHPhotoLibrary.requestAuthorization(for:.addOnly) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        // Foreground, bounded observation only. Never collect or persist sample contents.
        observing?.cancel()
        observing = Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(for:.seconds(1))
                guard !Task.isCancelled, let self, self.pending == item else { return }
                self.refresh()
            }
            guard !Task.isCancelled else { return }
            self?.closePending()
        }
    }
    func requestAlways() {
        refresh()
        guard states[.location] == .whileUsing, pending == nil, !attemptedAlways else { return }
        attemptedAlways = true
        UserDefaults.standard.set(true,forKey:"privacy.fullTimeRequestAttempted")
        location.requestAlwaysAuthorization()
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
        Task { @MainActor [weak self] in self?.refreshOnActivation() }
    }
    nonisolated func centralManagerDidUpdateState(_ sender:CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self,self.central === sender else { return }
            switch sender.state {
            case .poweredOn: self.radioKey = "上次检查：蓝牙已开启"
            case .poweredOff: self.radioKey = "上次检查：蓝牙已关闭"
            case .unsupported: self.bluetoothUnsupported = true; self.radioKey = "此设备不支持"
            case .unauthorized: self.radioKey = "上次检查：蓝牙访问不可用"
            case .resetting,.unknown: self.radioKey = "蓝牙设备状态尚未检查"
            @unknown default: self.radioKey = "系统未提供状态"
            }
            self.refresh()
            if self.pending == nil && sender.state != .unknown && sender.state != .resetting { self.central = nil }
        }
    }
}

struct PhonePrivacyView: View {
    let engine: SensorFusionEngine
    @StateObject private var store = PhonePrivacyStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("enableBackgroundRecording") private var background = true
    private func settings() {
        guard let url = URL(string:UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
    var body: some View {
        List {
            Section {
                ForEach(PrivacyItem.allCases) { item in permissionRow(item) }
            } header: { Text("系统隐私权限") } footer: {
                Text("仅在点选时请求。受限项目由系统或设备管理策略决定。此页不扫描信标、不保存运动样本，也不读取照片。")
            }
            Section("定位级别与精度") {
                if store.globalLocation == false {
                    Text("请先在系统的“隐私与安全性”中检查定位服务总开关。")
                }
                let status = store.states[.location] ?? .unknown
                Label(L(status.locationGranted ? (store.precise == true ? "精确位置已开启" : store.precise == false ? "仅大致位置" : "系统未提供状态") : "未获位置权限，精度不可用"),systemImage:"scope")
                    .accessibilityIdentifier("privacy.location.precision")
                if status == .whileUsing && background && !store.attemptedAlways {
                    Button("为后台记录请求始终定位") { store.requestAlways() }.disabled(store.pending != nil)
                } else if status.locationGranted {
                    Button("在系统设置管理定位") { settings() }
                }
            }
            Section {
                capability("实时活动与灵动岛",store.activitiesEnabled ? "系统允许实时活动" : "系统未允许实时活动","rectangle")
                capability("视频画中画",AVPictureInPictureController.isPictureInPictureSupported() ? "系统支持，播放时仍需可用" : "此设备不支持","pip")
                TimelineView(.periodic(from:.now,by:1)) { _ in
                    VStack(alignment:.leading,spacing:6) {
                        capability("相机当前状态",engine.cameraFeedPresentation.titleKey,"camera")
                        HStack(alignment:.firstTextBaseline,spacing:6) {
                            Image(systemName:"cube").accessibilityHidden(true)
                            Text(verbatim:engine.captureSummary)
                                .accessibilityIdentifier("privacy.camera.rgbd")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                capability("深度场景能力",ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) ? "支持场景深度，仍需前台相机" : "此设备不支持","cube")
                capability("后台记录",!background ? "应用内已关闭" : (store.states[.location]?.locationGranted == true ? "已开启；开始记录后可尝试后台运行" : "等待定位权限"),"clock")
                capability("蓝牙设备状态",store.radioKey,"antenna.radiowaves.left.and.right")
                if store.states[.bluetooth] == .allowed {
                    Button("检查蓝牙设备状态") { store.checkRadio() }.disabled(store.pending != nil)
                }
                capability("后台加速度备份",store.backupKey,"waveform.path")
                capability("后台模型执行","按实际签名与系统运行机会，不能在此授权","bolt")
            } header: { Text("功能与系统能力") } footer: {
                Text("本应用不请求普通通知。实时活动不是通知授权，画中画也不授予后台相机或持续运行时间。")
            }
            Button("打开系统设置") { settings() }.accessibilityIdentifier("privacy.openSettings")
        }.inspectorStyle().navigationTitle("权限与系统能力")
        .onAppear { store.refreshOnActivation() }
        .onChange(of:scenePhase) { _,new in
            if new == .active { store.refreshOnActivation() } else if new == .background { store.closePending() }
        }
        .onDisappear { store.closePending() }
    }
    private func permissionRow(_ item:PrivacyItem) -> some View {
        let state = store.states[item] ?? .unknown
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                Label(L(item.titleKey),systemImage:item.symbol); Spacer()
                Text(L(state.titleKey)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("privacy."+item.rawValue+".status")
            }
            if state.action == .request {
                Button("请求系统授权") { store.request(item) }
                    .disabled(store.pending != nil)
                    .accessibilityIdentifier("privacy."+item.rawValue+".request")
            } else if state.action == .settings {
                Button("在系统设置中管理") { settings() }
                    .accessibilityIdentifier("privacy."+item.rawValue+".settings")
            }
        }.buttonStyle(.borderless).accessibilityElement(children:.contain).padding(.vertical,2)
    }
    private func capability(_ key:String,_ value:String,_ symbol:String) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Label(L(key),systemImage:symbol)
            Text(L(value)).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
