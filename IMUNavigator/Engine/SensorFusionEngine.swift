import Foundation
import ARKit
import CoreMotion
import CoreLocation
import CoreBluetooth
import ActivityKit
import simd
import Combine
import SwiftUI
import AVFoundation
import CoreMedia
import CoreVideo

public struct RenderBounds {
    var center: CGPoint = .zero
    var maxRange: CGFloat = 1.0
    var minZ: Double = 0.0
    var maxZ: Double = 0.0
}

struct SystemDebugState {
    var rawAcc: simd_double3 = .zero
    var rawGyro: simd_double3 = .zero
    var alignmentOffset = 0.0
    var alignmentConfidence = 0.0
    var alignmentResidual: Double?
    var walkingConfidence = 0.0
    var vehicleUncertainty = 0.0
    var compassHeading: Double = 0
    var baroAlt: Double = 0.0
    var correctedAcc: simd_double3 = .zero
    var arkitState: String = "N/A"
    var arkitPos: simd_double3 = .zero
    var selectorStatus = L("旁路")
    var recurrentStatus = L("等待运动")
    var mlStatus: String = L("等待运动")
    var shortPrediction: SIMD2<Double>?
    var sequencePrediction: SIMD2<Double>?
    var shortReason = L("等待连续窗口")
    var sequenceReason = L("等待连续窗口")
    var shortApplied = 0.0
    var sequenceApplied = 0.0
    var shortCount = 0
    var sequenceCount = 0
    var imuFPS: Double = 0.0
    var mlFPS: Double = 0.0
    var shortEvidence = PhoneModelEvidence()
    var sequenceEvidence = PhoneModelEvidence()
    var modelContext = PhoneModelContext.foreground
}

enum LogLevel: String, CaseIterable, Comparable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
    
    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        let order: [LogLevel: Int] = [.debug: 0, .info: 1, .warning: 2, .error: 3]
        return order[lhs]! < order[rhs]!
    }
    
    var color: Color {
        switch self {
        case .debug: return .gray
        case .info: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

struct LogEntry: Hashable, Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let message: String
    
    var formattedString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return "[\(formatter.string(from: timestamp))] [\(level.rawValue)] \(message)"
    }
}

class AppLogger: ObservableObject {
    static let shared = AppLogger()
    @Published var logs: [LogEntry] = []
    
    func log(_ message: String, level: LogLevel = .info) {
        let entry = LogEntry(timestamp: Date(), level: level, message: message)
        DispatchQueue.main.async {
            self.logs.insert(entry, at: 0)
            if self.logs.count > 500 { self.logs.removeLast() }
        }
        print(entry.formattedString)
    }
}

class SensorFusionEngine: NSObject, ObservableObject, ARSessionDelegate, CLLocationManagerDelegate {
    @Published var isRecording = false
    var renderPoints: [TrackingPoint] = [] { didSet { cachedTrace = nil } }
    var chartPoints: [TrackingPoint] = []
    var renderBounds: RenderBounds = RenderBounds()

    
    var windowAR: [(TimeInterval, simd_double3)] = []; var windowBlind: [(TimeInterval, simd_double3)] = []
    
    var currentPoint: TrackingPoint?
    var totalDistance: Double = 0.0
    private var phoneSpeed = PhoneSpeedDisplay()
    func displayedSpeed(at uptime: Double) -> PhoneSpeedDisplay.Reading {
        guard isRecording else { return .waiting }
        return phoneSpeed.displayed(at:uptime)
    }
    func speedSourceLabel(_ reading: PhoneSpeedDisplay.Reading) -> String {
        reading.sourceLabel(locationEnabled: AppSettings.shared.recordGNSS, locationPermitted: mapAuthorized)
    }
    func dashboardSpeedMessage(_ reading: PhoneSpeedDisplay.Reading) -> PhoneSpeedDisplay.Reading.MissingMessage? {
        reading.missingMessage(locationEnabled:AppSettings.shared.recordGNSS, locationPermitted:mapAuthorized,
                               sensorDetail:speedMissingReason(reading))
    }
    /// When no current external reference is available, explain whether
    /// there is a separately usable short IMU window rather than spinning.
    func speedMissingReason(_ reading:PhoneSpeedDisplay.Reading) -> String? {
        guard reading.speed == nil, isRecording else { return nil }
        if backgroundMode || !awake { return "后台无新鲜速度参考" }
        if cameraActive { return "尚无连续场景位移或可靠地速" }
        guard let config else { return "无可靠速度参考" }
        return config.deviceBias == nil ? PhoneSpeedDisplay.DeltaState.uncalibrated.rawValue : phoneSpeed.deltaState.rawValue
    }
    /// Final archived sample, not a claim that ending recording stopped the phone.
    var finalSpeedPoint: TrackingPoint? { isRecording ? nil : lastPoint ?? currentPoint }

    @Published var statusText: String = "Ready"
    
    var activeEngine: String = "Initializing"
    var navState: String = "Initializing"
    var motionStateStr: String = "Unknown"
    var slamConfidence: String = "N/A"
    var sensorStatus: String = "Gyro/Mag Init"
    var isZUPTActive: Bool = false
    var autoAlignValueDisplay: Double = 0.0
    
    var liveEarthAcc = simd_double3(0,0,0)
    @Published var isCalibrating = false
    var calibrationProgress: Double = 0.0
    
    var debugState = SystemDebugState()
    
    @Published private(set) var travelMode: TravelMode = .automatic
    @Published private(set) var detectedTravel: TravelState = .pending
    private var classifier = TravelClassifier()
    private var footfalls = StepEvidence()
    private var restoreAfterRide = false
    var transit: Bool { travelMode == .vehicle }
    var returnCameraOverride: Bool { usingReturnCamera }

    func setTravelMode(_ value: TravelMode) {
        guard value != travelMode else { return }
        if isRecording { drainMotion() }
        footEvidenceUntil = -.infinity
        sceneSpeed = PhoneSceneSpeed()
        relativeScene = PhoneSceneSpeed()
        footStopWitness = FootSceneStopWitness()
        phoneSpeed.forgetLocal()
        travelMode = value
        guard isRecording else { return }
        Diagnostics.shared.event("mode.travel",["selection":value.rawValue])
        publish([.stage,.signal,.readings])
        updateLiveActivity()
    }

    private func changedTravel(_ riding: Bool) {
        phoneSpeed.forgetLocal()
        scene.clearAll()
        localization.resetScan()
        if riding && (localization.searching || historyGuidanceRequested) {
            if historyGuidanceRequested { resetHistoryPass() }
            restoreAfterRide = returnRequested
            localization.cancel()
            localization.message = "重定位已暂停"
        }
        releaseVisual()
        if !riding && restoreAfterRide {
            restoreAfterRide = false
            if returnRequested && cameraActive && awake && !backgroundMode { findCheckpoint() }
        }
        Diagnostics.shared.event("travel.transition",["vehicle":String(riding),"selection":travelMode.rawValue])
        publish([.stage,.signal,.readings])
        updateLiveActivity()
    }

    @Published var cameraActive = false
    @Published var archiveError: String?
    #if DEBUG && targetEnvironment(simulator)
    @Published var interruptedTripProbe: String?
    #endif
    var depthLabel = L("视觉惯导")
    var interruptedSamples = false
    var travelStatus: String {
        if nav.reacquiring { return L("核对卫星定位") }
        if nav.coastExhausted { return L("等待可靠定位") }
        if nav.outageSeconds>0 { return LF("惯性推算 · %.0f 秒",nav.outageSeconds) }
        return currentGNSS == nil ? L("乘车 · 无卫星信号") : L("乘车")
    }
    private var depthCoverage: Double?
    private var depthTime = -Double.infinity
    private var shakeUntil = -Double.infinity
    private var rotationSpeed = 0.0
    private var headingFilter = HeadingTracker()
    private let continuity = Continuity()
    private var stepGeneration = UUID()
    private var recoveredDistance = 0.0
    private var lastReport = -Double.infinity
    private var burstUntil = 0.0
    private var lastContext = ""
    private var backgroundMode = false
    private var sampleCount = 0
    private var maxDelta = 0.0
    private var lastFrameDate: Date?
    private var gap = 0.0
    private var lastGap = -Double.infinity
    var worldYaw: Double { bridge.cameraYaw }
    private let scene = SceneStore()
    var lastPresentationSampleDate: Date? { lastFrameDate }
    private var captureHandoff=TripCaptureHandoff()
    private var nativeRGBD:TripSynchronizedCamera?
    private var pendingARResume:(()->Void)?
    private var rgbd=TripCameraReceipt()
    private var captureReasonKey="尚未获取同步相机数据"
    private var lastRGBDLog = -Double.infinity
    private var cameraWasRunningAtResignation=false
    private var systemPiPConfirmed=false
    var tripPreviewFrame:((TripCameraPreviewSample,Double)->Void)?
    var clearTripPreview:(()->Void)?
    private var userWantsTripPreview:Bool {UserDefaults.standard.bool(forKey:"tripPiPCameraPreview")}
    func refreshTripPreviewConsent() {
        let permitted=systemPiPConfirmed && userWantsTripPreview && isRecording &&
            UIApplication.shared.isProtectedDataAvailable && AVCaptureDevice.authorizationStatus(for:.video) == .authorized
        nativeRGBD?.setPreviewEnabled(permitted)
        if !permitted {clearTripPreview?()}
    }

    private var captureHostNow:Double {CMClockGetTime(CMClockGetHostTimeClock()).seconds}
    private var captureNow:Double {rgbd.source == .avLocal ? captureHostNow : ProcessInfo.processInfo.systemUptime}
    var captureSummary:String {
        guard isRecording else {return L("未在记录")}
        guard rgbd.source != .none else {return L(captureReasonKey)}
        let now=captureNow
        let color=TripCameraReceipt.fresh(rgbd.rgb,now:now,limit:1)
        let depth=TripCameraReceipt.fresh(rgbd.depth,now:now,limit:1)
        let pose=TripCameraReceipt.fresh(rgbd.pose,now:now,limit:1)
        func flag(_ v:Bool)->String {L(v ? "新鲜" : "暂无新观测")}
        let source=L(rgbd.source == .avLocal ? "相机局部（未配准）" : "AR 同帧")
        let status=LF("%@ · RGB %@ · 深度 %@ · 配准位姿 %@",source,flag(color),flag(depth),flag(pose))
        guard rgbd.source == .avLocal,color,depth,let n=rgbd.validDepthSamples else {return status}
        if let d=rgbd.localMedianMeters {return status+" · "+LF("局部深度中位数 %.2f 米，%lld 个有效取样",Double(d),Int64(n))}
        return status+" · "+L("本帧无有效量程")
    }
    var capturePiPNote:String? {
        guard isRecording else {return nil}
        if rgbd.source == .avLocal {
            guard TripCameraReceipt.fresh(rgbd.rgb,now:captureHostNow,limit:1),
                  TripCameraReceipt.fresh(rgbd.depth,now:captureHostNow,limit:1) else {return L("暂无新同步帧，显示已保存的行程")}
            return L("同步图像与局部深度：无世界位姿")
        }
        return captureHandoff.phase != .idle || backgroundMode ? L(captureReasonKey) : nil
    }
    private func captureReceiptEvent(_ name:String,force:Bool=false) {
        guard isRecording else {return}
        let throttle=ProcessInfo.processInfo.systemUptime
        guard force || throttle-lastRGBDLog>=8 else {return}
        lastRGBDLog=throttle
        let now=captureNow
        let phase=UIApplication.shared.applicationState
        var fields=["capture_trip":epoch.uuidString,"system_pip_confirmed":String(systemPiPConfirmed),
                    "app_state":phase == .background ? "background" : phase == .inactive ? "inactive" : "active",
                    "source":rgbd.source.rawValue,"reason":captureReasonKey,
                    "rgb_count":String(rgbd.rgbCount),"depth_count":String(rgbd.depthCount),"registered_pose_count":String(rgbd.poseCount)]
        for (label,t) in [("rgb",rgbd.rgb),("depth",rgbd.depth),("registered_pose",rgbd.pose)] {
            fields[label+"_fresh"]=String(TripCameraReceipt.fresh(t,now:now,limit:1))
            if let t {fields[label+"_monotonic_s"]=String(format:"%.6f",t)}
        }
        if let n=rgbd.validDepthSamples {fields["valid_local_depth_samples"]=String(n)}
        if let d=rgbd.localMedianMeters {fields["local_median_m"]=String(format:"%.3f",d)}
        if name.hasPrefix("capture.native."),let nativeRGBD {fields["native_detail"]=String(nativeRGBD.lastDiagnostic.prefix(256))}
        Diagnostics.shared.event(name,fields)
    }
    // The player's *native* transition is necessary. A switch, an iOS scene
    // event, or the existence of a camera device never authorizes acquisition.
    func tripPiPCaptureWillStart() {
        guard isRecording,AppSettings.shared.enableBackgroundRecording,
              (cameraActive || cameraWasRunningAtResignation),
              (usingReturnCamera || AppSettings.shared.coreNavMode == .fusion) else {return}
        captureHandoff.willStart()
        attemptTripCapture()
    }
    func tripPiPCaptureDidStart() {
        systemPiPConfirmed=true;captureHandoff.didStart();refreshTripPreviewConsent()
        captureReceiptEvent("capture.system_pip_did_start",force:true)
    }
    func tripPiPCaptureEnded() {
        systemPiPConfirmed=false;captureReceiptEvent("capture.system_pip_handoff_ended",force:true)
        endTripPiPCapture()
    }
    private func attemptTripCapture() {
        guard captureHandoff.phase == .requested else {return}
        let background=UIApplication.shared.applicationState == .background || backgroundMode
        let allowed=isRecording && AppSettings.shared.enableBackgroundRecording &&
            AVCaptureDevice.authorizationStatus(for:.video) == .authorized && UIApplication.shared.isProtectedDataAvailable
        guard let token=captureHandoff.acquire(permitted:allowed,inBackground:background,arPaused:!cameraActive && cameraWasRunningAtResignation) else {
            if captureHandoff.phase == .idle {
                captureReasonKey=background ? "退到后台后不新开相机，保留行程快照" : "没有可用的摄像头授权，保留行程快照"
                captureReceiptEvent("capture.handoff_unavailable",force:true)
            }
            return
        }
        let service=nativeRGBD ?? TripSynchronizedCamera(); nativeRGBD=service
        let trip=epoch
        service.startIfEligible(arKitPaused:true,previewRequested:userWantsTripPreview,onPreview:{ [weak self] sample,t in
            guard let self,self.isRecording,self.epoch==trip,self.systemPiPConfirmed,self.captureHandoff.acceptsMeasurement(token),
                  self.userWantsTripPreview,UIApplication.shared.isProtectedDataAvailable else {return}
            self.tripPreviewFrame?(sample,t)
        },onState:{ [weak self] state in
            guard let self,self.isRecording,self.epoch==trip,self.captureHandoff.accepts(token) else {return}
            self.acceptNativeState(state)
        },onObservation:{ [weak self] frame in
            guard let self,self.isRecording,self.epoch==trip,self.captureHandoff.acceptsMeasurement(token),
                  UIApplication.shared.isProtectedDataAvailable else {return}
            let firstPair=self.rgbd.source != .avLocal || self.rgbd.rgb == nil
            if self.rgbd.source != .avLocal {self.rgbd.begin(.avLocal)}
            guard self.rgbd.acceptAV(color:frame.colorTime,depth:frame.depthTime,valid:frame.validDepthSamples,
                                     range:frame.medianRange,now:self.captureHostNow) else {return}
            self.captureReasonKey="已收到真实同步帧，无世界配准位姿"
            self.captureReceiptEvent("capture.rgbd",force:firstPair)
            if firstPair {self.updateLiveActivity();self.tripCaptureStatusDidChange?()}
            else {self.tripMediaDidChange?()}
        })
        refreshTripPreviewConsent()
    }
    private func acceptNativeState(_ state:TripRGBDCaptureState) {
        switch state {
        case .starting,.awaitingFrames,.receiving:
            // Even an AVFoundation running notification is not a measurement.
            if rgbd.source != .avLocal {captureReasonKey="等待真实同步图像与深度帧"}
        case .unsupported: captureReasonKey="系统未允许当前相机多任务采集，保留行程快照"
        case .unauthorized: captureReasonKey="没有可用的摄像头授权，保留行程快照"
        case .unprepared: captureReasonKey="无法安全交接摄像头，保留行程快照"
        case .interrupted: captureReasonKey="同步相机已中断，保留行程快照"
        case .cameraInUse: captureReasonKey="相机正由其他应用使用，显示行程"
        case .backgroundUnavailable: captureReasonKey="系统已暂停后台相机，显示行程"
        case .noCompatibleFormat: captureReasonKey="设备没有兼容的后置同步深度相机，显示行程"
        case .failed: captureReasonKey="同步相机不可用，保留行程快照"
        case .stopped: captureReasonKey="同步相机已停止，保留行程快照"
        }
        captureReceiptEvent("capture.native."+state.rawValue,force:true)
        tripCaptureStatusDidChange?()
        switch state {
        case .starting,.awaitingFrames,.receiving: break
        default: endTripPiPCapture(preserveReason:true)
        }
    }
    func endTripPiPCapture(preserveReason:Bool=false) {
        nativeRGBD?.setPreviewEnabled(false);clearTripPreview?()
        let wasActive=captureHandoff.phase == .trying || captureHandoff.phase == .requested
        guard let fence=captureHandoff.release() else {return}
        if wasActive && !preserveReason {captureReasonKey="同步相机已停止，保留行程快照"}
        captureReceiptEvent("capture.release",force:true)
        if rgbd.source == .avLocal {rgbd.begin(.none);updateLiveActivity()}
        let trip=epoch
        nativeRGBD?.stop { [weak self] in
            guard let self,self.captureHandoff.released(fence) else {return}
            if self.isRecording,self.epoch==trip {self.captureReceiptEvent("capture.hardware_released",force:true)}
            let resume=self.pendingARResume; self.pendingARResume=nil
            resume?()
        }
        tripCaptureStatusDidChange?()
    }
    private func afterNativeRelease(_ resume:@escaping ()->Void)->Bool {
        guard captureHandoff.phase == .trying || captureHandoff.phase == .releasing else {return false}
        pendingARResume=resume
        endTripPiPCapture()
        return true
    }
    @objc private func cameraDataProtected() {endTripPiPCapture()}

    private var cameraFeedUptime = -Double.infinity
    var cameraFeedPresentation: NavigationReadout.CameraFeed {
        if isRecording,rgbd.source == .avLocal,TripCameraReceipt.fresh(rgbd.rgb,now:captureHostNow,limit:1),
           TripCameraReceipt.fresh(rgbd.depth,now:captureHostNow,limit:1) {return .receivedLocalPair}
        return NavigationReadout.CameraFeed.state(recording:isRecording,foreground:awake && !backgroundMode,
            camera:cameraActive,interrupted:confidence=="Interrupted",lastFrame:cameraFeedUptime,
            now:ProcessInfo.processInfo.systemUptime)
    }
    var sceneSnapshot: CloudSnapshot? { scene.snapshot }
    var sceneDisplaySnapshot: CloudSnapshot? { scene.displaySnapshot }
    var sceneCameraDisplaySnapshot: CloudSnapshot? { scene.cameraDisplaySnapshot }
    // Allocate the live viewport with the authorized foreground AR session. Coverage
    // is deliberately asynchronous and must never gate the first measured frame.
    var canShowLiveDepth: Bool {
        cameraActive && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }


    func applyMemory(slam: Double,cloud: Double) {
        let settings = SceneWindow(slam:slam,cloud:cloud)
        scene.configure(settings)
        localization.updateScanWindow(seconds:settings.slam)
        publish([.stage])
    }

    var hasMotion: Bool { motion.isDeviceMotionAvailable }
    var worldOrigin: Vector? {
        guard cameraActive, nav.usedVisual, confidence == "Normal", !transit, !localization.searching,
              !historyGuidanceRequested || canDisplayHistoryGuidance else { return nil }
        return nav.visualPosition-arPosition
    }
    let presentation = NavigationPresentation()
    private var refresh = PresentationPolicy()
    private var dashboardVisible = false
    private var awake = true
    private var previews = Set<UUID>()
    private var modelPreviews = Set<UUID>()
    private var initialShort = 0
    private var initialSequence = 0
    private var visualWalkSince: Double?
    private var diagnosticsVisible: Bool { awake && !backgroundMode && !modelPreviews.isEmpty }

    func previewModels(_ id: UUID, active: Bool) {
        let wasVisible = !modelPreviews.isEmpty
        if active { modelPreviews.insert(id) } else { modelPreviews.remove(id) }
        guard wasVisible != !modelPreviews.isEmpty else { return }
        if !isRecording {
            modelFusion.reset(calibration:true)
            resetModelCounters()
        }
        configureMotion()
    }

    private func resetModelCounters() {
        frames = 0
        fpsTime = 0
        debugState.shortApplied = 0
        debugState.sequenceApplied = 0
        modelFusion.resetEvidence()
        initialShort = modelFusion.shortCount
        initialSequence = modelFusion.sequenceCount
        lastPredictions = initialShort+initialSequence
        predictionRates.removeAll(keepingCapacity:true)
        debugState.mlFPS = 0
        updateModelInfo(applied:false)
    }

    private func updateModelInfo(applied: Bool) {
        debugState.shortEvidence = modelFusion.shortEvidence
        debugState.sequenceEvidence = modelFusion.sequenceEvidence
        debugState.modelContext = modelFusion.context
        debugState.recurrentStatus = modelFusion.sequenceStatus
        debugState.mlStatus = modelFusion.shortStatus
        debugState.shortPrediction = modelFusion.shortPrediction
        debugState.sequencePrediction = modelFusion.sequencePrediction
        debugState.shortReason = modelFusion.shortReason
        debugState.sequenceReason = modelFusion.sequenceReason
        debugState.shortCount = max(0,modelFusion.shortCount-initialShort)
        debugState.sequenceCount = max(0,modelFusion.sequenceCount-initialSequence)
        debugState.selectorStatus = modelFusion.summary(applied:applied)
    }
    private var lastSettings = -Double.infinity
    private var limited = false
    private var hot = false
    private var waiting: ArraySlice<MotionSample> = []

    func displayDashboard(_ visible: Bool) {
        dashboardVisible = visible
        if visible {
            scene.refresh(at:ProcessInfo.processInfo.systemUptime)
            refresh = PresentationPolicy()
            publish([.stage,.signal,.readings])
        }
    }

    func previewMotion(_ id: UUID, active: Bool) {
        if active { previews.insert(id) } else { previews.remove(id) }
        configureMotion()
    }

    // Passive video display hook only. No effect on sensor configuration or scheduling.
    var tripMediaDidChange:(() -> Void)?
    var tripCaptureStatusDidChange:(() -> Void)?

    private func publish(_ output: PresentationPolicy.Output) {
        tripMediaDidChange?()
        guard dashboardVisible && awake && !backgroundMode && !output.isEmpty else { return }
        presentation.update(output,path:!renderPoints.isEmpty || !prefixPath.isEmpty,map:geoReference != nil || tripMapHasFix,
                            riding:isRecording && nav.isRiding)
    }

    private func configureMotion() {
        let needed = isRecording || (awake && (isCalibrating || !previews.isEmpty || !modelPreviews.isEmpty))
        if needed {
            motion.deviceMotionUpdateInterval = isRecording ? 1/200.0 : diagnosticsVisible ? 1/100.0 : 1/50.0
            if !motion.isDeviceMotionActive { startMotion() }
        } else if motion.isDeviceMotionActive {
            pipeline.stop(motion)
            waiting = []
            fpsTime = 0
            frames = 0
            debugState.imuFPS = 0
        }
    }

    var visualTimestamp: Double { nav.visualTime }
    let localization = Relocalization()
    private(set) var geoReference: GeoReference?
    private var binding = WorldBinding()
    private var timeline = LocalTimeline()
    private var boundFixTime = -Double.infinity
    private var returnRequested = false
    private var pendingManualPath: [Vector]?
    private(set) var manualReturn = false
    private var retryRequired = false
    var waitingForEndpoint: Bool { returnRequested }
    var positionUnreliable: Bool { nav.coastExhausted || nav.reacquiring }
    var heightUncertain: Bool { pressure.uncertain && config?.recordBarometer == true }
    var relativeEstimate: Bool { nav.outageSeconds>0 }
    @Published private var usingReturnCamera = false
    private var recoveredName: String?
    private var cachedTrace: [Vector]?
    private var prefixPath = [Vector]() { didSet { cachedTrace = nil } }
    private var referenceCount = 0
    private var recordedTrace: [Vector] {
        referenceCount == 0 ? trace : Array(trace.dropFirst(referenceCount))
    }
    var priorTrace: [Vector] { prefixPath }
    var previewHeight: Double { prefixPath.last?.z ?? 0 }
    var trace: [Vector] {
        if let cachedTrace { return cachedTrace }
        var output = prefixPath
        output.reserveCapacity(output.count+renderPoints.count)
        for p in renderPoints { output.append(Vector(p.x,p.y,p.z)) }
        cachedTrace = output
        return output
    }

    func toggleBacktrack() {
        guard localization.returning || (!transit && (!isRecording || !nav.isRiding)) else { return }
        if !isRecording {
            startReturnFromCheckpoint()
        } else if !returnRequested && !localization.searching {
            if historyGuidanceRequested {
                finishHistoryReturn();localization.beginTrip(endpoint:false)
                updateLiveActivity();publish([.stage,.signal,.readings]);return
            }
            localization.backtrack(recordedTrace)
            manualReturn = false
            localization.advance(nav.position)
            updateLiveActivity()
            Diagnostics.shared.event(localization.returning ? "return.begin" : "return.end")
        }
    }

    func saveCheckpoint() { saveLocation(finish:false) }
    func saveEndpointAndStop() { saveLocation(finish:true) }

    private var journeyCaptureCount = 0
    private var lastWaypointDistance = 0.0
    private var automaticReturnArchive:UUID?
    private var historyMaps:[TripAutomaticReturn.Map]=[],mapSearch:TripAutomaticReturn.Search?
    private var boundArchive:UUID?,mapHeading:Double?
    private var historyWatchdog:Task<Void,Never>?
    private var coordinateBreakPending=false,historyPointSelected=false
    private var mapFrameTime = -Double.infinity
    var historyGuidanceRequested:Bool { automaticReturnArchive != nil }
    var historyScanStatus:String? {
        guard historyGuidanceRequested,localization.searching,let phase=mapSearch?.progress else { return nil }
        return phase.verifying ? L("请留在原地，正在复核刚才的匹配") : LF("请留在原地，正在扫描地图 %lld/%lld",Int64(phase.number),Int64(phase.total))
    }
    private var unsafeForWalkingMap:Bool {
        if transit || nav.isRiding { return true }
        if let mode,mode.confidence != .low,mode.automotive || mode.cycling,
           (-300.0...1.0).contains(mode.startDate.timeIntervalSinceNow) { return true }
        if let fix=currentGNSS,fix.speedAccuracy>=0,fix.speedAccuracy<1.5,abs(fix.timestamp.timeIntervalSinceNow)<2,fix.speed>4.5 { return true }
        return false
    }
    private func watchHistory(_ token:UUID) {
        historyWatchdog?.cancel()
        historyWatchdog=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                guard let self,self.epoch==token,self.isRecording,self.historyGuidanceRequested else { return }
                guard self.awake,!self.backgroundMode,self.cameraActive else { continue }
                let now=ProcessInfo.processInfo.systemUptime
                if self.confirmedReturnArchive != nil && (now-self.mapFrameTime>=0.30 || self.unsafeForWalkingMap) {
                    self.resetHistoryPass();self.publish([.stage,.readings,.signal]);self.updateLiveActivity()
                }
                if self.localization.expired(now) { _=self.finishMapAttempt() }
            }
        }
    }
    @Published private(set) var confirmedHistoryOrdinal:Int?
    private var confirmedReturnArchive:UUID?
    var automaticReturnDisplay:TripAutomaticReturn.Display? {
        TripAutomaticReturn.display(request:automaticReturnArchive,accepted:confirmedReturnArchive,
            returning:localization.returning,fresh:selectedGoalPositionFresh,searching:localization.searching)
    }
    var canDisplayHistoryGuidance:Bool { automaticReturnArchive == nil || automaticReturnDisplay == .found }
    var guidanceTarget: Vector? {
        guard localization.returning, !returnRequested, !localization.searching,
              canDisplayHistoryGuidance, !positionUnreliable, !interruptedSamples,
              !transit, !nav.isRiding, !localization.pointGoal || selectedGoalPositionFresh else { return nil }
        return localization.target
    }
    var selectedGoalPositionFresh: Bool {
        awake && !backgroundMode && !transit && !nav.isRiding && bridge.ready &&
        (!historyGuidanceRequested || (confirmedReturnArchive == automaticReturnArchive && localization.onActiveHistoryLeg(nav.position) &&
            TripAutomaticReturn.freshMap(now:ProcessInfo.processInfo.systemUptime,frame:mapFrameTime,foreground:awake && !backgroundMode,
                                         camera:cameraActive,walkingAllowed:!unsafeForWalkingMap))) &&
        cameraActive && confidence == "Normal" && nav.usedVisual && !positionUnreliable && !interruptedSamples &&
            !localization.searching && abs(ProcessInfo.processInfo.systemUptime-nav.visualTime)<0.30
    }
    var selectedGoalHeading: Double? { selectedGoalPositionFresh ? (historyGuidanceRequested ? mapHeading : headingFilter.degrees) : nil }
    private var waypointAttempt = -Double.infinity
    private var closingAt: Date?
    func finishTrip() {
        guard isRecording,closingAt == nil else { return }
        localization.yieldAutomaticWaypoint()
        drainMotion()
        guard !localization.busy,!localization.searching,!returnRequested,!manualReturn,
              cameraActive,nav.usedVisual,nav.distance>=1,recordedTrace.count>=2 else { stopRecording(); return }
        saveLocation(finish:true,automatic:true)
    }

    private func saveLocation(finish: Bool, automatic: Bool = false, waypointOnly: Bool = false) {
        guard isRecording,closingAt == nil else { return }
        if !waypointOnly { localization.yieldAutomaticWaypoint() }
        if !automatic { drainMotion() }
        let route = recordedTrace
        if finish && (nav.distance<1 || route.count<2) {
            if automatic { stopRecording(); return }
            localization.message = "轨迹太短"
            return
        }
        guard cameraActive,bridge.ready,nav.usedVisual,confidence=="Normal",!unsafeForWalkingMap,rotationSpeed<1.6,
              abs(ProcessInfo.processInfo.systemUptime-nav.visualTime)<0.12 else {
            if automatic { if finish { stopRecording() }; return }
            localization.message = "请等待视觉追踪正常"
            return
        }
        let token = epoch
        let path = RouteRecovery.bounded(route,end:nav.position)
        let occupied = finish ? [] : Relocalization.waypointSlots(token)
        // A full trip set is never overwritten silently. A further manual
        // save still updates the global checkpoint and explains the limit.
        let slot = JourneyBookmarks.slots.first(where:{ !occupied.contains($0) })
        if waypointOnly && slot == nil { return }
        if finish {
            closingAt = Date()
            writer?.flush(nav.distance) // Map capture can take seconds; the route must not wait.
        }
        localization.save(arSession,epoch:epoch,position:nav.position,distance:nav.distance,path:path,
                          reference:AppSettings.shared.recordGNSS ? geoReference : nil,frameYaw:bridge.cameraYaw,
                          saveEndpoint:finish,automatic:automatic,waypointOnly:waypointOnly,archiveSlot:slot,routeSampleID:lastPoint?.id,failure:{ [weak self] in
            guard finish,let self,self.epoch==token,self.isRecording else { return }
            if !automatic {
                self.closingAt = nil
                self.drainMotion(flush:false)
                return
            }
            Diagnostics.shared.event("endpoint.unavailable")
            self.stopRecording()
        }) { [weak self] in
            guard let self,self.epoch==token else { return }
            if finish { self.stopRecording() }
            else if let slot,Relocalization.hasWaypoint(token,slot:slot) {
                self.journeyCaptureCount += 1; self.lastWaypointDistance = self.nav.distance
            }
        }
    }

    func startReturnFromCheckpoint(historyID: UUID? = nil, waypoint: Bool = false, slot:Int = 0, goal:PersonalRouteGoal? = nil, samples:PersonalRouteSamples? = nil, rebaseThrough:Int? = nil) {
        guard !isRecording else { return }
        if let goal, historyID != goal.archive || !goal.samples.indices.contains(goal.index) {
            archiveError = L("记录点与地图不符"); return
        }
        var maps:[TripAutomaticReturn.Map]=[],destination=goal
        if let historyID {
            maps=TripAutomaticReturn.maps(endpoint:Relocalization.hasEndpoint(historyID),slots:Relocalization.waypointSlots(historyID),preferred:waypoint ? .waypoint(slot) : nil)
            guard !maps.isEmpty,let src=samples ?? goal?.samples,!src.isEmpty else { archiveError=L("未找到已存场景，当前位置和方向不可用");return }
            if destination==nil { destination=PersonalRouteGoal(archive:historyID,samples:src,index:0,rebaseThrough:rebaseThrough) }
        } else if !localization.endpointAvailable && !localization.available { return }
        guard !transit, motion.isDeviceMotionAvailable, ARWorldTrackingConfiguration.isSupported else {
            archiveError = L("当前无法恢复视觉定位")
            return
        }
        let permission = AVCaptureDevice.authorizationStatus(for:.video)
        guard permission != .denied && permission != .restricted else {
            archiveError = L("请允许访问相机")
            return
        }
        startRecording(returning:true,historyID:historyID,waypoint:waypoint,slot:slot,goal:destination,maps:maps,selectedPoint:goal != nil)
    }

    func startManualReturn(_ path: [Vector]) {
        guard !isRecording,!transit,motion.isDeviceMotionAvailable else {
            archiveError = L("无法开始记录")
            return
        }
        guard let aligned = RouteRecovery.manualPath(path,facing:0) else {
            archiveError = L("路线过短或首段方向不明")
            return
        }
        startRecording(manualPath:aligned)
    }

    func findCheckpoint() {
        guard isRecording, cameraActive || returnRequested, !backgroundMode, awake, !transit, !nav.isRiding,
              !localization.busy, !localization.searching else { return }
        if historyGuidanceRequested { resetHistoryPass() }
        guard localization.selectedAvailable || historyGuidanceRequested else { mapUnavailable(); return }
        let access = AVCaptureDevice.authorizationStatus(for:.video)
        guard access != .denied && access != .restricted else {
            localization.message = "请允许访问相机"
            return
        }
        if !cameraActive { usingReturnCamera = true }
        retryRequired = false
        archiveError = nil
        restoreCamera()
    }

    let arSession = ARSession()
    private let pipeline = MotionPipeline()
    private let motion = CMMotionManager()
    private let activity = CMMotionActivityManager()
    private let location = CLLocationManager()
    private let barometer = CMAltimeter()
    private let pedometer = CMPedometer()
    private var bleScanner: BluetoothScanner?
    private var liveActivity: Activity<INSActivityAttributes>?
    private var nav = Navigation()
    private var movingCalibration = PhoneMovingCalibration()

    func cameraFreeCalibrationStatus(at time: Double) -> PhoneMovingCalibration.Status {
        movingCalibration.status(at:time,enabled:config?.cameraFreeLearning == true)
    }
    private var bridge = FrameContinuity()
    private var stillness = Stillness()
    private var pressure = PressureAid()
    private var satellite: SatelliteFix?
    private var mapArchive = TripMapArchive()
    private var lastMapDeliveredAt = -Double.infinity
    private var latestMapFix:CLLocation?
    private var tripMapHasFix = false
    private var mapAuthorized = false
    var liveMapPermitted: Bool { mapAuthorized && AppSettings.shared.recordGNSS }
    func tripMapSnapshot() -> TripMapSnapshot {
        guard AppSettings.shared.recordGNSS, !isRecording || mapAuthorized else { return .init() }
        return mapArchive.snapshot()
    }
    private var currentGNSS: CLLocation?
    private var barometerID = UUID()
    private var acceptLocationUptime = -Double.infinity
    private var groundClock = GroundClock()
    private var currentBaroAlt: Double?
    private var mode: CMMotionActivity?
    private var writer: SessionWriter?
    private var config: SamplingPolicy?
    private var epoch = UUID()
    private var started = 0.0
    private var savedDistance = 0.0
    private var lastSave = -Double.infinity
    private var lastUI = 0.0
    private var lastLive = 0.0
    private var lastPoint: TrackingPoint?
    private var pointCounter = 1
    private var calibration = QuietCalibration()
    private var completion: (() -> Void)?
    var currentArchive: URL? { writer?.url }
    private var fpsTime = 0.0
    private var frames = 0
    private var remaining = 0.0
    private var stepUntil = 0.0
    private let modelFusion = VelocityFusion()
    private var lastPredictions = 0
    private var predictionRates = [(elapsed:Double,successes:Int)]()
    private var sessionClock = SessionClock(uptime:0,wall:Date())
    private var stepLedger = StepLedger()
    private var ground: GroundObservation?
    private var lastGround: GroundObservation?
    private var footEvidenceUntil = -Double.infinity
    private var relativeScene = PhoneSceneSpeed() // camera-local display only
    private var sceneSpeed = PhoneSceneSpeed()
    private var footStopWitness = FootSceneStopWitness()
    private func pedestrianFrame(at t: Double) -> Bool {
        guard !transit, !nav.isRiding else { return false }
        // A relative pose on a train is not an Earth-frame velocity, even if
        // tracking and every LiDAR pixel look perfect. Require a foot context.
        if mode?.confidence != .low, mode?.automotive == true || mode?.cycling == true { return false }
        if let g=ground, let stamp=g.measuredUptime, (0.0..<2.0).contains(t-stamp), g.speed>5 { return false }
        return travelMode == .pedestrian || t<footEvidenceUntil
    }
    private var cameraStart = Double.infinity
    private var resumePausedSession = false
    private var draining = false
    @Published private(set) var finishingArchives = Set<URL>()
    private var blind = Vector.zero
    private var blindV = Vector.zero
    private var walkingAlignment = WalkingAlignment()
    private var confidence = "N/A"
    private var arPosition = Vector.zero
    private var uncertainty = TripPositionUncertainty()

    override init() {
        super.init()
        scene.onDisplayChange = { [weak self] in
            guard let self, self.awake, !self.backgroundMode else { return }
            self.publish([.stage])
        }
        arSession.delegate = self
        arSession.delegateQueue = .main
        mapAuthorized = location.authorizationStatus == .authorizedAlways || location.authorizationStatus == .authorizedWhenInUse
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.pausesLocationUpdatesAutomatically = false
        let center = NotificationCenter.default
        center.addObserver(self, selector:#selector(resignActive), name:UIApplication.willResignActiveNotification, object:nil)
        center.addObserver(self, selector:#selector(cameraDataProtected), name:UIApplication.protectedDataWillBecomeUnavailableNotification, object:nil)
        center.addObserver(self, selector:#selector(background), name:UIApplication.didEnterBackgroundNotification, object:nil)
        center.addObserver(self, selector:#selector(resume), name:UIApplication.didBecomeActiveNotification, object:nil)
        for orphan in Activity<INSActivityAttributes>.activities {
            Task { await orphan.end(nil,dismissalPolicy:.immediate) }
        }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--verify-handoff") { startLifecycleProbe() }
        if let mode = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--preview-phone-speed-") }) {
            isRecording = true
            acceptLocationUptime = -.infinity
            // Drive actual Core Location delegate, selection policy and dashboard.
            // Deliberately poor position accuracy with good scalar speed.
            Task { @MainActor [weak self] in
                for i in 0..<45 {
                    guard let self, self.isRecording else { break }
                    if mode.hasSuffix("moving") || mode.hasSuffix("stop") || (i == 0 && mode.hasSuffix("stale")) {
                        let speed = mode.hasSuffix("stop") ? 0.12 : 14.2
                        let fix = CLLocation(coordinate:.init(latitude:0,longitude:0),altitude:0,
                            horizontalAccuracy:100,verticalAccuracy:-1,course:-1,courseAccuracy:-1,
                            speed:speed,speedAccuracy:0.2,timestamp:Date())
                        self.locationManager(self.location,didUpdateLocations:[fix])
                    }
                    try? await Task.sleep(for:.seconds(1))
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--stress-ui") {
            Task { @MainActor [weak self] in
                for tick in 1...9000 {
                    guard let self else { return }
                    self.objectWillChange.send()
                    self.debugState.imuFPS = 180+Double(tick%20)
                    self.autoAlignValueDisplay = sin(Double(tick)/60)*5
                    let t = Double(tick)/60
                    self.windowAR.append((t,Vector(t,sin(t),0)))
                    self.windowBlind.append((t,Vector(t,sin(t*1.02),0)))
                    if self.windowAR.count>300 { self.windowAR.removeFirst(); self.windowBlind.removeFirst() }
                    if tick%30==0 {
                        try? String(tick).write(to:URL.documentsDirectory.appendingPathComponent("ui-stress.count"),atomically:true,encoding:.utf8)
                    }
                    try? await Task.sleep(for:.milliseconds(16))
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-models") {
            Task { @MainActor [weak self] in
                let result = URL.documentsDirectory.appendingPathComponent("models.ready")
                var confirmed = false
                for _ in 0..<4000 {
                    guard let self else { return }
                    if self.diagnosticsVisible {
                        self.replayMotion(at:ProcessInfo.processInfo.systemUptime)
                        if !confirmed, self.debugState.shortCount>0, self.debugState.sequenceCount>0 {
                            confirmed = true
                            let counts = "\(self.debugState.shortCount) \(self.debugState.sequenceCount)"
                            try? Data(counts.utf8).write(to:result,options:.atomic)
                        }
                    }
                    try? await Task.sleep(for:.milliseconds(10))
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-route") {
            statusText = "模拟轨迹"
            let route = [Vector(0,0,0),Vector(6,4,0.2),Vector(6,14,1.6),Vector(13,16,2.6),
                         Vector(16,14,2.9),Vector(15,5,3.3),Vector(21,3,3.8),Vector(25,6,4.4),Vector(24,14,4.8)]
            for (start,end) in zip(route,route.dropFirst()) {
                for i in 0...36 {
                    let f = Double(i)/36
                    let p = start+(end-start)*f + Vector(sin(f * .pi)*0.2,0,0)
                    let d = i == 0 ? 0 : length(end-start)/36
                    totalDistance += d
                    let point = TrackingPoint(id:renderPoints.count,timestamp:totalDistance,source:.arkitVIO,
                        x:p.x,y:p.y,z:p.z,speed:1.4,heading:354,stepDisplacement:d,headingChange:0,
                        distanceFromStart:length(p),bearingFromStart:30,cumulativeError:0.4,instantaneousError:0.02,
                        residual:0.01,accResidual:0.05,isZUPTActive:false,slamConfidence:"Normal",
                        latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,
                        acceleration:nil,rotationRate:nil,bleDevices:nil)
                    renderPoints.append(point)
                }
            }
            if let fixture=ProcessInfo.processInfo.arguments.first(where:{ $0.hasPrefix("--map-fixture-") }) {
                renderPoints = TripMapUITestFixture.points(fixture)
                for point in renderPoints { mapArchive.observeSaved(point) }
                tripMapHasFix = mapArchive.snapshot().system.tip != nil
                presentation.update([.stage,.readings],path:true,map:true)
            }
            if ProcessInfo.processInfo.arguments.contains("--preview-resume-cloud") {
                // One bounded input only. Nothing injects another sample on resume.
                let now = ProcessInfo.processInfo.systemUptime
                scene.submitAccepted(stamp:now,now:now) {
                    ((0..<384).map { i in SIMD3<Float>(Float(i%24),Float(i/24),1) }, [])
                }
                isRecording = true
            }
            currentPoint = renderPoints.last
            // Seed the same presentation snapshot the real acquisition path publishes.
            // Without this, a route-only preview can stay on Start Navigation:
            // there is no live IMU tick in a simulator to announce its first path.
            presentation.update([.stage,.readings,.signal],path:!renderPoints.isEmpty,
                                map:geoReference != nil || tripMapHasFix)
            chartPoints = Array(renderPoints.suffix(150))
            renderBounds.minZ = 0
            renderBounds.maxZ = 4.8
            if ProcessInfo.processInfo.arguments.contains("--preview-archive") {
                let url = URL.documentsDirectory.appendingPathComponent("IMUNavigator.json")
                let meta = SessionMetadata(startTime:Date()-43,recordingMode:"preview",timeInterval:0,spaceInterval:0,
                                           initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
                let example = TrackingSession(id:UUID(),metadata:meta,endTime:Date(),points:renderPoints,totalDistance:totalDistance)
                if ProcessInfo.processInfo.arguments.contains("--linked-history") {
                    let folder = URL.applicationSupportDirectory.appendingPathComponent("ReturnEndpoints",isDirectory:true)
                    try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    let fixture = folder.appendingPathComponent(example.id.uuidString+".plist")
                    // File presence exercises the entry point, never a successful AR match.
                    try! Data("simulator".utf8).write(to:fixture,options:.atomic)
                    if ProcessInfo.processInfo.arguments.contains("--linked-waypoint") {
                        let directory = URL.applicationSupportDirectory.appendingPathComponent("JourneyWaypoints",isDirectory:true)
                        try! JourneyBookmarks.retain(fixture,id:example.id,in:directory)
                        if ProcessInfo.processInfo.arguments.contains("--linked-pair") {
                            try! JourneyBookmarks.retain(fixture,id:example.id,in:directory,slot:1)
                        }
                    }
                }
                try! JSONEncoder().encode(example).write(to:url,options:.atomic)
            }
            if ProcessInfo.processInfo.arguments.contains("--preview-return") || ProcessInfo.processInfo.arguments.contains("--preview-hud") {
                isRecording = true
                nav.position = trace.last!
                nav.distance = totalDistance
                toggleBacktrack()
                precondition(localization.returning && localization.distanceLeft>40)
                presentation.update([.signal,.stage,.readings],path:true,map:false)
                recordModeProbe("initial")
            }
        }
        #endif
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { statusText = "IMU unavailable"; return }
        let available = CMMotionManager.availableAttitudeReferenceFrames()
        let frame: CMAttitudeReferenceFrame = available.contains(.xMagneticNorthZVertical) ? .xMagneticNorthZVertical : .xArbitraryCorrectedZVertical
        pipeline.start(motion,frame:frame) { [weak self] in self?.drainMotion(flush:false) }
    }

    private func drainMotion(flush: Bool = true) {
        guard !draining,closingAt == nil else { return }
        draining = true
        defer { draining = false }
        if waiting.isEmpty || flush {
            let incoming = pipeline.drain()
            if incoming.dropped>0 { Diagnostics.shared.event("motion.overflow",["samples":String(incoming.dropped)]) }
            if waiting.isEmpty { waiting = incoming.samples[...] }
            else { waiting.append(contentsOf:incoming.samples) }
        }
        let limit = flush || !awake ? waiting.count : min(waiting.count,16)
        for _ in 0..<limit {
            guard let frame = waiting.popFirst() else { break }
            sample(frame)
        }
        if !waiting.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.drainMotion(flush:false) }
            return
        }
        if cameraActive && localization.expired(ProcessInfo.processInfo.systemUptime) {
            if historyGuidanceRequested { _=finishMapAttempt();return }
            localization.cancel()
            runCamera(reset:true)
            Diagnostics.shared.event("relocalization.timeout")
            retryRequired = returnRequested
            localization.message = waitingForEndpoint ? "未识别终点" : "未识别原点位，已接续局部轨迹"
        }
        if confirmedReturnArchive != nil,ProcessInfo.processInfo.systemUptime-mapFrameTime>0.35 { resetHistoryPass() }
        if historyGuidanceRequested,returnRequested,!retryRequired,!localization.searching,!localization.busy,
           cameraActive,awake,!backgroundMode,!unsafeForWalkingMap,confidence != "Interrupted" { restoreCamera() }
    }

    func startRecording(returning: Bool = false, historyID: UUID? = nil, waypoint: Bool = false, slot:Int = 0, goal:PersonalRouteGoal? = nil, maps:[TripAutomaticReturn.Map] = [], selectedPoint:Bool = false, manualPath: [Vector]? = nil) {
        guard !isRecording, motion.isDeviceMotionAvailable else { return }
        pendingARResume=nil;cameraWasRunningAtResignation=false;systemPiPConfirmed=false;rgbd=TripCameraReceipt();lastRGBDLog = -.infinity
        captureReasonKey="尚未获取同步相机数据"
        UIApplication.shared.isIdleTimerDisabled = true
        let s = AppSettings.shared
        config = SamplingPolicy()
        scene.clearAll()
        scene.configure(.saved())
        debugState = SystemDebugState()
        autoAlignValueDisplay = 0
        navState = "Initializing"
        slamConfidence = "N/A"
        sensorStatus = "Gyro/Mag Init"
        setModelContext(.foreground)
        modelFusion.reset(calibration:true)
        resetModelCounters()
        visualWalkSince = nil
        lastGround = nil
        ground = nil
        phoneSpeed = PhoneSpeedDisplay()
        groundClock = GroundClock()
        footEvidenceUntil = -.infinity
        sceneSpeed = PhoneSceneSpeed()
        relativeScene = PhoneSceneSpeed()
        footStopWitness = FootSceneStopWitness()
        depthTime = -.infinity
        depthCoverage = nil
        shakeUntil = -.infinity
        resumePausedSession = false
        lastReport = -.infinity
        frames = 0
        fpsTime = 0
        epoch = UUID()
        let token = epoch
        started = ProcessInfo.processInfo.systemUptime
        journeyCaptureCount = 0
        lastWaypointDistance = 0
        automaticReturnArchive=returning ? historyID : nil;confirmedReturnArchive=nil
        confirmedHistoryOrdinal=nil;boundArchive=nil;mapHeading=nil;mapFrameTime = -.infinity
        coordinateBreakPending=false;historyMaps=maps;historyPointSelected=selectedPoint
        mapSearch=maps.isEmpty ? nil : .init(maps)
        waypointAttempt = started
        Diagnostics.shared.begin(token)
        Diagnostics.shared.event("record.start",["build":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "422","mode":s.coreNavMode.rawValue,"background":String(s.enableBackgroundRecording),"storage":s.storageFormat.rawValue,"model":UserDefaults.standard.string(forKey:"modelBackend") ?? "ane","hz_request":"200","zupt_g":String(s.zuptThreshold),"zupt_rad_s":String(s.zuptGyroThreshold)],sync:true)
        lastFrameDate = nil
        recoveredDistance = 0
        sampleCount = 0
        maxDelta = 0
        lastContext = ""
        backgroundMode = false
        burstUntil = started+4
        let firstWall=Date()
        sessionClock = SessionClock(uptime:started,wall:firstWall)
        _ = groundClock.refresh(wall:firstWall.timeIntervalSince1970,uptime:started)
        savedDistance = 0
        lastSave = -.infinity
        lastUI = 0
        lastLive = 0
        nav = Navigation()
        movingCalibration = PhoneMovingCalibration()
        headingFilter = HeadingTracker()
        gap = 0
        lastGap = -.infinity
        bridge = FrameContinuity()
        stillness = Stillness()
        currentPoint = nil
        lastPoint = nil
        pointCounter = 1
        totalDistance = 0
        isZUPTActive = false
        currentGNSS = nil
        pressure = PressureAid()
        satellite = nil
        currentBaroAlt = nil
        mode = nil
        classifier.reset()
        detectedTravel = .pending
        restoreAfterRide = false
        remaining = 0
        stepUntil = 0
        blind = .zero
        blindV = .zero
        walkingAlignment = WalkingAlignment()
        uncertainty = TripPositionUncertainty()
        interruptedSamples = false
        depthLabel = L("视觉惯导")
        mapArchive = TripMapArchive(); lastMapDeliveredAt = -.infinity; latestMapFix = nil; tripMapHasFix = false
        binding = WorldBinding()
        geoReference = nil
        timeline = LocalTimeline()
        boundFixTime = -.infinity
        retryRequired = false
        returnRequested = returning
        pendingManualPath = manualPath
        manualReturn = manualPath != nil
        usingReturnCamera = returning
        recoveredName = nil
        prefixPath = []
        referenceCount = 0
        localization.beginTrip(endpoint:returning && (historyID != nil || localization.endpointAvailable),historyID:historyID,waypoint:waypoint,slot:slot)
        localization.desiredGoal=goal
        if let map=mapSearch?.current { localization.selectHistoryMap(map) }
        renderPoints = []
        renderBounds = RenderBounds()
        chartPoints = []
        windowAR = []
        windowBlind = []
        archiveError = nil
        let meta = SessionMetadata(startTime:Date(),recordingMode:s.recordingMode.rawValue,timeInterval:s.recordIntervalTime,spaceInterval:s.recordIntervalSpace,initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
        writer = SessionWriter(meta,format:s.storageFormat,id:epoch)
        writer?.onError = { [weak self] message in
            guard let self else { return }
            Diagnostics.shared.event("storage.error",["record":token.uuidString],sync:true)
            if self.epoch==token && self.isRecording {
                self.archiveError = L("写入失败，记录已停止。")+" "+message
                self.stopRecording()
            } else if !self.isRecording {
                self.archiveError = L("上次记录未能完整保存。")+" "+message
            } else {
                AppLogger.shared.log(L("上次记录写入失败。")+" "+message,level:.error)
            }
        }
        isRecording = true
        writer?.flush(0) // A started trip with no delivered sample is still an honest empty trip.
        configureMotion()
        publish([.stage,.signal,.readings])
        acceptLocationUptime = ProcessInfo.processInfo.systemUptime
        configureLocation()
        continuity.begin(token,allowed:s.enableBackgroundRecording)
        configureBeaconObservation()
        configurePressure(s.recordBarometer)
        if CMMotionActivityManager.isActivityAvailable() {
            activity.startActivityUpdates(to:.main) { [weak self] state in
                guard let self,self.epoch==token,let state,
                      state.startDate >= (self.mode?.startDate ?? .distantPast) else { return }
                self.mode = state
            }
        }
        beginSteps(from:Date())
        if historyGuidanceRequested { watchHistory(token) }
        if returning { restoreCamera() }
        else { switchNavMode(to:s.coreNavMode) }
        activityStart = Date()
        activeEngine = "INS"
        motionStateStr = "Initializing"
        startLiveActivity()
    }

    private func beginSteps(from start: Date) {
        stepGeneration = UUID()
        let token = stepGeneration
        pedometer.stopUpdates()
        stepLedger.begin(at:start)
        footEvidenceUntil = -.infinity
        footfalls = StepEvidence()
        footfalls.observe(total:0,at:start.timeIntervalSince1970)
        if CMPedometer.isStepCountingAvailable() || CMPedometer.isDistanceAvailable() {
            pedometer.startUpdates(from:start) { [weak self] data,_ in
                guard let data else { return }
                let end = data.endDate, count = data.numberOfSteps.intValue, distance = data.distance?.doubleValue
                DispatchQueue.main.async {
                    guard let self, token == self.stepGeneration && self.isRecording else { return }
                    self.footfalls.observe(total:count,at:end.timeIntervalSince1970)
                    guard let distance else { return }
                    let delta = self.stepLedger.consume(total:distance,until:end)
                    if delta>0 && !self.nav.isRiding && !self.transit {
                        self.remaining += delta
                        self.stepUntil = ProcessInfo.processInfo.systemUptime+1
                    }
                }
            }
        }
    }

    private func closeStepInterval() {
        guard remaining>0 else { return }
        nav.distance += remaining
        recoveredDistance += remaining
        Diagnostics.shared.event("steps.settled",["meters":String(remaining)])
        remaining = 0
    }

    private func recordTransition(_ name: String) {
        burstUntil = ProcessInfo.processInfo.systemUptime+6
        Diagnostics.shared.event(name,["heading":String(headingFilter.degrees ?? 0),"yaw_offset_rad":String(bridge.angle),"distance":String(nav.distance),"speed":String(nav.reportedSpeed),"engine":activeEngine,"tracking":confidence,"samples":String(sampleCount)],sync:true)
    }

    private func report(_ frame: MotionSample, source: TrackingSource) {
        let t = frame.timestamp
        let context = [source.rawValue,confidence,motionStateStr,navState].joined(separator:"/")
        let changed = context != lastContext
        if changed { lastContext = context; burstUntil = t+3 }
        guard changed || t-lastReport>=0.09 else { return }
        let detail = UserDefaults.standard.object(forKey:"diagnosticDetail") as? Bool ?? true
        guard changed || t-lastReport >= (detail ? (t<burstUntil ? 0.09 : 0.5) : 5) else { return }
        lastReport = t
        func f(_ x: Double) -> String { String(format:"%.4f",x) }
        var fields = ["state":context,"sensor_s":f(t),"background":String(backgroundMode),"max_dt":f(maxDelta),"imu_hz":f(debugState.imuFPS),"speed":f(nav.reportedSpeed),"heading":f(headingFilter.degrees ?? 0),"sigma_v":f(sqrt(nav.variance)),"distance":f(nav.distance),"residual":f(length(nav.residual)),"thermal":String(ProcessInfo.processInfo.thermalState.rawValue)]
        // 'speed' is the legacy filter diagnostic; never treat it as an observation.
        let displayed = displayedSpeed(at:t)
        fields["filter_speed_mps"] = f(nav.reportedSpeed)
        fields["display_speed"] = displayed.speed.map(f) ?? "-"
        fields["display_speed_source"] = displayed.source.rawValue
        fields["position_uncertainty_m"] = f(uncertainty.cumulative)
        fields["recent_uncertainty_m"] = uncertainty.lastSecond.map(f) ?? "-"
        fields["zupt_applied"] = String(nav.stopped)
        maxDelta = 0
        if detail {
            fields["gyro_rad_s"] = f(rotationSpeed)
            fields["magnetic"] = String(frame.magnetic)
            fields["acc_enu"] = [nav.corrected.x,nav.corrected.y,nav.corrected.z].map(f).joined(separator:",")
            fields["depth_coverage"] = depthCoverage.map(f) ?? "-"
            fields["yaw_rad"] = f(bridge.angle)
            fields["camera_yaw_rad"] = f(bridge.cameraYaw)
            fields["frame_ready"] = String(bridge.ready)
            fields["camera_offset_ms"] = f(bridge.timeOffset*1000)
            fields["offset_confidence"] = f(bridge.timeConfidence)
            fields["yaw_residual"] = bridge.yawResidual.map(f) ?? "-"
            fields["walk_alignment"] = f(walkingAlignment.angle)
            fields["walk_confidence"] = f(walkingAlignment.confidence)
            fields["travel_selection"] = travelMode.rawValue
            fields["travel_detected"] = String(describing:detectedTravel)
            fields["coast_seconds"] = f(nav.outageSeconds)
            fields["vehicle_sigma_m"] = f(nav.vehicleUncertainty)
            fields["coast_exhausted"] = String(nav.coastExhausted)
            fields["gnss_recheck"] = String(nav.reacquiring)
            fields["gnss_sigma"] = currentGNSS.map { f($0.horizontalAccuracy) } ?? "-"
            fields["baro_motion"] = String(pressure.sustained)
            fields["baro_uncertain"] = String(pressure.uncertain)
            fields["barometer_m"] = currentBaroAlt.map(f) ?? "-"
            fields["ronin"] = debugState.mlStatus
            fields["tartan"] = debugState.recurrentStatus
            fields["selection"] = debugState.selectorStatus
            fields["ronin_count"] = String(debugState.shortCount)
            fields["tartan_count"] = String(debugState.sequenceCount)
            fields["model_execution_context"] = modelFusion.context.rawValue
            for (model,receipt) in [("ronin",modelFusion.shortEvidence),("tartan",modelFusion.sequenceEvidence)] {
                fields[model+"_fresh"] = String(receipt.fresh)
                fields[model+"_eligible"] = String(receipt.eligible)
                fields[model+"_adopted"] = String(receipt.adopted)
                fields[model+"_background_emitted"] = String(receipt.backgroundEmitted)
                fields[model+"_background_adopted"] = String(receipt.backgroundAdopted)
            }
            fields["ronin_gate"] = debugState.shortReason
            fields["tartan_gate"] = debugState.sequenceReason
            fields["velocity_applied"] = String(nav.usedLearned)
            fields["velocity_weight"] = f(nav.learnedWeight)
            fields["velocity_confidence"] = f(modelFusion.confidence)
            fields["ronin_applied_s"] = f(debugState.shortApplied)
            fields["tartan_applied_s"] = f(debugState.sequenceApplied)
            fields["cloud_points"] = String(scene.snapshot?.points.count ?? 0)
            fields["acc_residual"] = f(nav.accelerationResidual)
        }
        Diagnostics.shared.event(changed ? "state" : "sample",fields)
    }

    func stopRecording() {
        guard isRecording else { return }
        drainMotion()
        closeStepInterval()
        let end = closingAt ?? Date()
        closingAt = nil
        pendingARResume=nil;cameraWasRunningAtResignation=false;endTripPiPCapture()
        captureReceiptEvent("capture.trip_end",force:true);rgbd.begin(.none)
        scene.clearAll() // A stopped trip may only be restored from explicitly saved local maps.
        recordTransition("record.stop")
        finishHistoryReturn()
        localization.backtrack([])
        returnRequested = false
        pendingManualPath = nil
        manualReturn = false
        usingReturnCamera = false
        isRecording = false
        travelMode = .automatic
        detectedTravel = .pending
        epoch = UUID()
        let stoppedEpoch = epoch
        let finalDistance = nav.distance
        let archive = writer
        if let archive {
            finishingArchives.insert(archive.url)
            // Do not hold the final delivered points only in RAM during the pedometer timeout.
            archive.flush(finalDistance)
        }
        writer = nil
        totalDistance = finalDistance
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler:nil)
        continuity.finish { [weak self] extra in
            let distance = finalDistance+extra
            if let self, self.epoch == stoppedEpoch { self.totalDistance = distance }
            guard let archive else {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                return
            }
            archive.flush(distance,finish:true,end:end) { [weak self] in
                self?.finishingArchives.remove(archive.url)
                Diagnostics.shared.barrier { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
            }
        }
        configureMotion()
        UIApplication.shared.isIdleTimerDisabled = false
        suspendCamera()
        modelFusion.reset(calibration:true)
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
        activity.stopActivityUpdates()
        barometerID = UUID()
        barometer.stopRelativeAltitudeUpdates()
        pedometer.stopUpdates()
        bleScanner?.stopScanning()
        bleScanner = nil
        stopLiveActivity()
        statusText = "Stopped"
        phoneSpeed = PhoneSpeedDisplay()
        activeEngine = "Stopped"
        navState = "Stopped"
        isZUPTActive = false
        publish([.stage,.signal,.readings])
    }

    private func configureLocation() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--verify-handoff") { return }
        #endif
        let settings = AppSettings.shared
        let background = settings.enableBackgroundRecording
        location.allowsBackgroundLocationUpdates = background
        if settings.recordGNSS || background {
            location.requestWhenInUseAuthorization()
            location.startUpdatingLocation()
        } else { location.stopUpdatingLocation() }
    }

    private func configurePressure(_ enabled: Bool) {
        barometerID = UUID()
        barometer.stopRelativeAltitudeUpdates()
        pressure = PressureAid()
        currentBaroAlt = nil
        guard enabled,CMAltimeter.isRelativeAltitudeAvailable() else { return }
        let id = barometerID
        let start = ProcessInfo.processInfo.systemUptime
        barometer.startRelativeAltitudeUpdates(to:.main) { [weak self] data,_ in
            guard let self,self.isRecording,self.barometerID == id,let data,data.timestamp>=start else { return }
            let altitude = data.relativeAltitude.doubleValue
            self.currentBaroAlt = altitude
            self.pressure.ingest(height:altitude,stamp:data.timestamp,z:self.nav.position.z,
                                 constrained:self.nav.usedVisual || self.nav.stopped,
                                 riding:self.transit || self.nav.isRiding)
        }
    }

    func changeModelBackend() {
        modelFusion.changeBackend()
        if isRecording { Diagnostics.shared.event("mode.backend") }
    }

    func changeSensors() {
        guard isRecording else { return }
        updatePolicy(at:ProcessInfo.processInfo.systemUptime)
        refreshBackgroundModelContext()
    }

    private func updatePolicy(at time: Double) {
        let next = SamplingPolicy()
        defer { config = next; lastSettings = time }
        guard let old = config else { return }
        if old.recordBarometer != next.recordBarometer {
            configurePressure(next.recordBarometer)
        }
        if old.recordGNSS != next.recordGNSS {
            invalidateGround(at:ProcessInfo.processInfo.systemUptime)
            binding.restore(geoReference)
            writer?.geoReference = next.recordGNSS ? geoReference : nil
            configureLocation()
        }
        if old.axisCalibration != next.axisCalibration || old.cameraFreeLearning != next.cameraFreeLearning {
            phoneSpeed.forgetDelta()
            movingCalibration.reset()
        }
        if old.axisCalibration != next.axisCalibration || old.enableDynamicCalibration != next.enableDynamicCalibration {
            nav.resetCalibration()
            stillness = Stillness()
            walkingAlignment = WalkingAlignment()
            modelFusion.reset(calibration:true)
        }
        if old.enableAutoAlignment != next.enableAutoAlignment { walkingAlignment = WalkingAlignment() }
        if old.enableZUPT != next.enableZUPT || old.zuptThreshold != next.zuptThreshold ||
            old.zuptGyroThreshold != next.zuptGyroThreshold {
            stillness = Stillness()
            nav.quietTime = 0
        }
        if old.recordGNSS != next.recordGNSS || old.recordBarometer != next.recordBarometer ||
            old.recordAcceleration != next.recordAcceleration || old.vehicleMounted != next.vehicleMounted {
            Diagnostics.shared.event("mode.sensors",["gnss":String(next.recordGNSS),"pressure":String(next.recordBarometer),
                                                    "motionLog":String(next.recordAcceleration),"mounted":String(next.vehicleMounted)])
        }
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        AppSettings.shared.enableBackgroundRecording = enabled
        guard isRecording else { return }
        configureLocation()
        continuity.setBackgroundEnabled(enabled)
        refreshBackgroundModelContext()
        if !enabled && backgroundMode { stopRecording() }
    }

    // A navigation/location session and callbacks are the execution opportunity.
    // Neither ActivityKit nor entitlement metadata is a source of runtime time.
    private func setModelContext(_ next: PhoneModelContext) {
        guard modelFusion.context != next else { return }
        modelFusion.setContext(next)
        updateModelInfo(applied:false)
        if isRecording { Diagnostics.shared.event("model.context",["state":next.rawValue]) }
    }

    private func refreshBackgroundModelContext() {
        guard backgroundMode else { return }
        let status = location.authorizationStatus
        let next = PhoneModelContext.background(recording:isRecording,
            enabled:AppSettings.shared.enableBackgroundRecording,requestedLocation:AppSettings.shared.recordGNSS,
            authorized:status == .authorizedAlways || status == .authorizedWhenInUse,
            hasLocationSession:continuity.hasLocationSession)
        setModelContext(next)
    }

    // A real wall/uptime discontinuity starts a new range of valid map
    // timestamps; neither a normal location gap nor an old batched fix does.
    @discardableResult
    private func refreshMeasurementClock(uptime:Double,wall:Date,refreshSession:Bool = false)->Bool {
        let changed=groundClock.refresh(wall:wall.timeIntervalSince1970,uptime:uptime)
        if changed {
            invalidateGround(at:uptime)
            mapArchive.beginClockEpoch()
        }
        if changed || refreshSession { sessionClock.refresh(uptime:uptime,wall:wall) }
        return changed
    }

    private func invalidateGround(at uptime:Double) {
        movingCalibration.reset()
        acceptLocationUptime=uptime
        mapArchive.split(); lastMapDeliveredAt = -.infinity; latestMapFix=nil
        phoneSpeed.forgetLocation(); nav.discardGroundAnchor(); classifier.forgetLocation()
        ground=nil; lastGround=nil; currentGNSS=nil; satellite=nil
        boundFixTime = -.infinity; timeline=LocalTimeline(); nav.positionAid=PositionAid()
        modelFusion.reset(calibration:true)
        publish(.readings); updateLiveActivity(force:true)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let permitted = manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
        if mapAuthorized != permitted {
            mapAuthorized=permitted
            invalidateGround(at:ProcessInfo.processInfo.systemUptime)
            publish(.stage) // invalidateGround already withdraws the old speed immediately.
        }
        refreshBackgroundModelContext()
    }

    private func resetHistoryPass() {
        guard historyGuidanceRequested else { return }
        confirmedReturnArchive=nil;confirmedHistoryOrdinal=nil;mapHeading=nil;mapFrameTime = -.infinity
        localization.backtrack([]);mapSearch = .init(historyMaps)
        if let map=mapSearch?.current { localization.selectHistoryMap(map) }
        returnRequested=true;retryRequired=false
        localization.message="未找到可信的当前匹配，自动回溯已暂停"
    }
    private func finishHistoryReturn() {
        historyWatchdog?.cancel();historyWatchdog=nil
        automaticReturnArchive=nil;confirmedReturnArchive=nil;confirmedHistoryOrdinal=nil
        historyMaps=[];mapSearch=nil;boundArchive=nil;mapHeading=nil;mapFrameTime = -.infinity
        historyPointSelected=false;localization.desiredGoal=nil
    }
    private func finishMapAttempt(point:Vector? = nil,index:Int? = nil)->Bool {
        guard var scan=mapSearch else { return false }
        let next=scan.finish(point:point,index:index);mapSearch=scan
        switch next {
        case .accept: return true
        case .unavailable: localization.cancel();mapUnavailable()
        case .scan(let map):
            localization.selectHistoryMap(map)
            let token=epoch
            DispatchQueue.main.async { [weak self] in
                guard let self,self.epoch==token,self.returnRequested,self.mapSearch?.current==map,
                      self.cameraActive,self.awake,!self.backgroundMode,!self.unsafeForWalkingMap,!self.retryRequired else { return }
                self.restoreCamera()
            }
        }
        return false
    }
    private func releaseVisual(preserveRelative:Bool = false) {
        sceneSpeed = PhoneSceneSpeed()
        if !preserveRelative { relativeScene = PhoneSceneSpeed(); phoneSpeed.forgetVisual() }
        footStopWitness = FootSceneStopWitness()
        if confirmedReturnArchive != nil { resetHistoryPass() }
        nav.disconnect()
        walkingAlignment.interrupt()
        visualWalkSince = nil
        modelFusion.visual(time:0,point:nil)
        stepLedger.setEnabled(!nav.isRiding && !transit,at:lastFrameDate ?? Date())
    }

    @objc private func resignActive() {
        awake = false
        phoneSpeed.forgetDelta()
        configureMotion()
        setModelContext(.inactive)
        guard isRecording else { return }
        drainMotion()
        writer?.flush(nav.distance)
        if cameraActive {cameraWasRunningAtResignation=true}
        resumePausedSession = cameraActive && !localization.searching
        scene.sealForReview()
        suspendCamera()
        attemptTripCapture()
    }

    private func suspendCamera() {
        if historyGuidanceRequested { resetHistoryPass() }
        localization.cancel()
        let wasActive=cameraActive
        cameraActive=false
        if rgbd.source == .arScene {
            captureReceiptEvent("capture.ar_pausing",force:true);rgbd.begin(.none)
            captureReasonKey="相机已暂停，未采集新帧"
        }
        if isRecording && wasActive { drainMotion() }
        cameraFeedUptime = -.infinity
        arSession.pause()
        confidence = "Paused"
        releaseVisual()
        if historyGuidanceRequested { publish([.stage,.readings,.signal]);updateLiveActivity() }
    }

    func configureBeaconObservation() {
        let permission = CBManager.authorization
        guard UserDefaults.standard.bool(forKey:"recordNearbyBeacons"),isRecording,awake,!backgroundMode,
              permission == .allowedAlways || permission == .notDetermined else {
            bleScanner?.stopScanning()
            bleScanner = nil
            return
        }
        if bleScanner == nil {
            bleScanner = BluetoothScanner()
            bleScanner?.startScanning()
        }
    }

    @objc private func background() {
        guard isRecording, !backgroundMode else { return }
        bleScanner?.stopScanning(); bleScanner = nil
        setModelContext(.inactive)
        scene.sealForReview() // Also handles transitions with no prior resignation callback.
        if cameraActive { suspendCamera() }
        if captureHandoff.phase == .requested {
            // If AVKit delivered no foreground handoff, background entry isn't
            // a second opportunity to open hardware.
            _=captureHandoff.acquire(permitted:false,inBackground:true,arPaused:!cameraActive)
            captureReasonKey="退到后台后不新开相机，保留行程快照"
            captureReceiptEvent("capture.handoff_unavailable",force:true)
        }
        drainMotion()
        if !AppSettings.shared.enableBackgroundRecording { stopRecording(); return }
        let task: UIBackgroundTaskIdentifier = writer == nil ? .invalid : UIApplication.shared.beginBackgroundTask(expirationHandler:nil)
        backgroundMode = true
        refreshBackgroundModelContext()
        continuity.background()
        recordTransition("background")
        statusText = "Background"
        activeEngine = "INS"
        updateLiveActivity()
        writer?.flush(nav.distance) {
            Diagnostics.shared.barrier { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        }
    }

    @objc private func resume() {
        awake = true
        configureMotion()
        setModelContext(.foreground)
        guard isRecording, UIApplication.shared.applicationState == .active else { return }
        refreshMeasurementClock(uptime:ProcessInfo.processInfo.systemUptime,wall:Date(),refreshSession:true)
        drainMotion()
        let wasBackground = backgroundMode
        cameraWasRunningAtResignation=false;endTripPiPCapture()
        backgroundMode = false
        scene.refresh(at:ProcessInfo.processInfo.systemUptime)
        configureBeaconObservation()
        publish([.stage,.signal,.readings])
        recordTransition("foreground")
        if (usingReturnCamera || AppSettings.shared.coreNavMode == .fusion) && ARWorldTrackingConfiguration.isSupported {
            if !retryRequired && (returnRequested || (wasBackground && localization.nearby(epoch:epoch,recovered:recoveredName,at:nav.position))) && !transit && !nav.isRiding && localization.selectedAvailable {
                restoreCamera()
            } else if !cameraActive {
                runCamera(reset:wasBackground || !resumePausedSession)
            }
        } else { statusText = "INS" }
        resumePausedSession = false
        updateLiveActivity()
        #if DEBUG && targetEnvironment(simulator)
        if wasBackground && ProcessInfo.processInfo.arguments.contains("--verify-handoff") { finishLifecycleProbe() }
        #endif
    }

    private func runCamera(reset: Bool) {
        guard isRecording, (usingReturnCamera || AppSettings.shared.coreNavMode == .fusion),
              !backgroundMode, UIApplication.shared.applicationState == .active else { return }
        let trip=epoch
        if afterNativeRelease({[weak self] in guard let self,self.epoch==trip else {return}; self.runCamera(reset:reset)}) {return}
        rgbd.begin(.arScene)
        captureReasonKey="等待真实同步图像与深度帧"
        releaseVisual()
        cameraActive = true
        phoneSpeed.forgetDelta()
        cameraFeedUptime = -.infinity
        cameraStart = ProcessInfo.processInfo.systemUptime
        if reset { scene.reset(); localization.resetScan() }
        bridge.begin(at:cameraStart,reset:reset)
        depthCoverage = nil
        confidence = "Initializing"
        arSession.run(SceneDepth.configuration(),options:reset ? [.resetTracking,.removeExistingAnchors] : [])
        statusText = "Fusion"
    }

    private func mapUnavailable() {
        if historyGuidanceRequested {
            retryRequired=true;returnRequested=true
            if localization.message != "记录与地图不连续，当前位置和方向不可用" {
                localization.message="未找到已存场景，当前位置和方向不可用"
            }
            if AppSettings.shared.coreNavMode == .pureIMU {
                usingReturnCamera=false;cameraActive=false;cameraFeedUptime = -.infinity;arSession.pause()
                rgbd.begin(.none);captureReasonKey="相机已暂停，未采集新帧"
                confidence="Paused";releaseVisual();statusText="INS"
            } else { runCamera(reset:true) }
            // Keep the explicit selection awaiting a real match. Never silently
            // switch its destination UI to coordinates from a fresh local track.
            publish([.stage,.readings,.signal]);updateLiveActivity()
            return
        }
        retryRequired = false
        returnRequested = false
        localization.message = "地图不可用，保留当前轨迹"
        if usingReturnCamera && AppSettings.shared.coreNavMode == .pureIMU {
            usingReturnCamera = false
            suspendCamera()
            statusText = "INS"
        } else { runCamera(reset:true) }
        archiveError = L("地图不可用，保留当前轨迹")
        Diagnostics.shared.event("relock.map_unavailable")
        publish([.stage,.readings,.signal])
        updateLiveActivity()
    }

    private func restoreCamera() {
        guard isRecording,!backgroundMode,UIApplication.shared.applicationState == .active,
              (usingReturnCamera || AppSettings.shared.coreNavMode == .fusion),
              !localization.busy,!localization.searching else { return }
        let trip=epoch
        if afterNativeRelease({[weak self] in guard let self,self.epoch==trip else {return}; self.restoreCamera()}) {return}

        if historyGuidanceRequested,mapSearch?.current==nil {
            guard !retryRequired else { return }
            resetHistoryPass()
        }
        if historyGuidanceRequested && unsafeForWalkingMap { localization.message="未找到可信的当前匹配，自动回溯已暂停";return }
        releaseVisual()
        rgbd.begin(.arScene);captureReasonKey="等待真实同步图像与深度帧"
        cameraActive = true
        phoneSpeed.forgetDelta()
        cameraFeedUptime = -.infinity
        cameraStart = ProcessInfo.processInfo.systemUptime
        scene.sealForReview() // preserve accepted points in session axes, never AR inputs
        scene.reset()
        localization.resetScan()
        bridge.begin(at:cameraStart,reset:true)
        depthCoverage = nil
        confidence = "Relocalizing"
        statusText = "Fusion"
        if !localization.restore(arSession,completion:{ [weak self] success in
            guard let self,self.isRecording,self.cameraActive else { return }
            if !success {
                if self.historyGuidanceRequested { _=self.finishMapAttempt() } else { self.mapUnavailable() }
                return
            }
            self.cameraStart = ProcessInfo.processInfo.systemUptime
            self.bridge.begin(at:self.cameraStart,reset:true)
        }) {
            if historyGuidanceRequested { _=finishMapAttempt() } else { mapUnavailable() }
        }
    }

    func switchNavMode(to mode: CoreNavMode) {
        AppSettings.shared.coreNavMode = mode
        if mode == .pureIMU {pendingARResume=nil;cameraWasRunningAtResignation=false;endTripPiPCapture()}
        movingCalibration.reset()
        guard isRecording else { return }
        usingReturnCamera = false
        phoneSpeed.forgetDelta()
        if mode == .fusion && cameraActive && !retryRequired { return }
        drainMotion()
        scene.reset()
        if cameraActive || localization.searching { suspendCamera() }
        else { releaseVisual() }
        modelFusion.reset(calibration:false)
        resumePausedSession = false
        retryRequired = false
        confidence = "Paused"
        statusText = backgroundMode ? "Background" : "INS"
        if returnRequested { localization.message = "重定位已暂停" }
        if mode == .fusion, awake, !backgroundMode, ARWorldTrackingConfiguration.isSupported {
            if returnRequested && !transit && !nav.isRiding { restoreCamera() }
            else { runCamera(reset:true) }
        }
        #if DEBUG && targetEnvironment(simulator)
        recordModeProbe(mode == .fusion ? "fusion" : "inertial")
        #endif
        Diagnostics.shared.event("mode.navigation",["mode":mode.rawValue,"return":String(localization.returning)])
        publish([.stage,.signal,.readings])
        updateLiveActivity()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        guard cameraActive else { return }
        scene.sealForReview()
        if historyGuidanceRequested { resetHistoryPass() }
        releaseVisual()
        cameraFeedUptime = -.infinity
        if rgbd.source == .arScene {captureReceiptEvent("capture.ar_interrupted",force:true);rgbd.begin(.none)}
        captureReasonKey="同步相机已中断，保留行程快照"
        confidence = "Interrupted"
        updateLiveActivity()
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        if cameraActive && confidence == "Interrupted" && !localization.searching {
            if historyGuidanceRequested && !unsafeForWalkingMap { restoreCamera() } else { runCamera(reset:false) }
        }
    }


    func session(_ session: ARSession, didFailWithError error: Error) {
        suspendCamera()
        if returnRequested {
            retryRequired = true
            localization.message = "当前无法恢复视觉定位"
        }
        statusText = "INS · AR unavailable"
        AppLogger.shared.log(error.localizedDescription,level:.warning)
    }

    private func resetRelativeScene() {
        relativeScene=PhoneSceneSpeed()
        phoneSpeed.forgetRelative()
    }

    /// Only original, fresh ARWorldTracking poses in one gravity-aligned local
    /// frame. Never needs travel classification, a learned bias, or Earth yaw.
    private func observeRelativeScene(_ frame:ARFrame,now:Double,riding:Bool,range:()->Double?) {
        guard case .normal = frame.camera.trackingState,
              (0.0..<0.25).contains(now-frame.timestamp), frame.timestamp>=shakeUntil, rotationSpeed<1.6,
              !localization.searching, !localization.busy, !waitingForEndpoint else {
            resetRelativeScene();return
        }
        guard relativeScene.wantsFrame(frame.timestamp) else {return}
        let c=frame.camera.transform.columns
        func horizontalFrame(_ v:SIMD4<Float>)->Vector { Vector(Double(v.x),-Double(v.z),Double(v.y)) }
        let pose=PhoneSceneSpeed.Pose(time:frame.timestamp,point:horizontalFrame(c.3),
            forward:horizontalFrame(-c.2),range:range())
        relativeScene.observeRelative(pose)
        guard let s=relativeScene.current(at:now) else {phoneSpeed.forgetRelative();return}
        phoneSpeed.observeRelative(speed:s.horizontal,measured:s.time,now:now,riding:riding)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now=ProcessInfo.processInfo.systemUptime
        guard closingAt == nil,cameraActive,isRecording,awake,!backgroundMode,
              frame.timestamp>=cameraStart,frame.timestamp>nav.visualTime,rgbd.source == .arScene else {return}
        let image=frame.capturedImage,depth=frame.sceneDepth?.depthMap
        guard rgbd.acceptAR(time:frame.timestamp,now:now,
               hasRGB:CVPixelBufferGetWidth(image)>0 && CVPixelBufferGetHeight(image)>0,
               hasDepth:depth.map {CVPixelBufferGetWidth($0)>0 && CVPixelBufferGetHeight($0)>0} ?? false) else {return}
        defer {captureReceiptEvent("capture.ar")}
        cameraFeedUptime = frame.timestamp
        let settings = AppSettings.shared
        // Local depth display is independent of world tracking. Vehicle/interior
        // observations remain excluded from ground speed, SLAM and route history.
        if frame.timestamp-depthTime>0.2 {
            depthCoverage = SceneDepth.coverage(frame)
            depthTime = frame.timestamp
        }
        if historyGuidanceRequested && unsafeForWalkingMap {
            if localization.searching || confirmedReturnArchive != nil { resetHistoryPass() }
            releaseVisual();confidence="乘车";return
        }
        if transit || nav.isRiding {
            // The vehicle path still disconnects *all* navigation/teacher VIO.
            // An interior scene can only describe the phone relative to what it sees.
            releaseVisual(preserveRelative:true)
            observeRelativeScene(frame,now:now,riding:true) { hot ? nil : SceneDepth.centralRange(frame) }
            confidence = "乘车"
            return
        }
        if frame.timestamp < shakeUntil {
            releaseVisual()
            confidence = "晃动"
            return
        }
        if localization.searching && localization.busy { resetRelativeScene();return }
        localization.observeRestoreState(frame)
        if confirmedReturnArchive != nil {
            guard case .normal=frame.camera.trackingState,frame.timestamp-mapFrameTime<0.30,
                  localization.maintainsHistoryWorld(frame,position:nav.position) else { resetHistoryPass();return }
        }
        let c = frame.camera.transform.columns
        func enu(_ v: SIMD4<Float>) -> Vector { Vector(Double(v.x),-Double(v.z),Double(v.y)) }
        if case .normal = frame.camera.trackingState {
            guard bridge.fit(time:frame.timestamp,x:enu(c.0),y:enu(c.1),z:enu(c.2)) else {
                if bridge.ready { resetRelativeScene();return }
                if !localization.searching { confidence = "对齐中" }
                releaseVisual()
                return
            }
            if bridge.didRestoreHeading {
                headingFilter = HeadingTracker()
                walkingAlignment = WalkingAlignment()
            }
        } else if !bridge.ready {
            confidence = "Initializing"
            releaseVisual()
            return
        }
        if localization.searching {
            let t = c.3
            let camera = Vector(Double(t.x),-Double(t.z),Double(t.y))
            guard let (checkpoint,point) = localization.match(frame,position:camera,rotationSpeed:rotationSpeed) else {
                if historyGuidanceRequested && localization.historyPlacementRejected {
                    localization.cancel();mapSearch=nil;mapUnavailable()
                }
                return
            }
            if let ref = checkpoint.geoReference,settings.recordGNSS,let gps = currentGNSS,
               gps.horizontalAccuracy>0,gps.horizontalAccuracy<8,abs(gps.timestamp.timeIntervalSinceNow)<1.5,
               let mapped = ref.coordinate(point) {
                let separation = gps.distance(from:CLLocation(latitude:mapped.latitude,longitude:mapped.longitude))
                if separation>max(35,5*(gps.horizontalAccuracy+ref.accuracy)) {
                    if historyGuidanceRequested {
                        localization.cancel();mapSearch=nil;mapUnavailable()
                        localization.message="卫星位置与定位点不符，请核对后重扫";return
                    }
                    runCamera(reset:true)
                    retryRequired = returnRequested
                    localization.message = "卫星位置与定位点不符，请核对后重扫"
                    Diagnostics.shared.event("relock.conflict")
                    return
                }
            }
            var returnPath = checkpoint.path
            let explicit=historyPointSelected && returnRequested
            if historyGuidanceRequested {
                guard let placement=localization.selectedPlacement,finishMapAttempt(point:point,index:placement.index) else { return }
                returnPath=placement.ending(at:point)
                confirmedHistoryOrdinal=placement.index+1
            }
            closeStepInterval()
            let delta = bridge.pinMatchedMap(savedYaw:checkpoint.frameYaw ?? 0)
            headingFilter = HeadingTracker()
            walkingAlignment = WalkingAlignment()
            if checkpoint.epoch != epoch && recoveredName != checkpoint.name && boundArchive != checkpoint.epoch {
                recoveredName = checkpoint.name
                let shift = point-FrameContinuity.rotate(nav.position,by:delta)
                let rebase = RouteRebase(lastID:pointCounter-1,shift:shift,yaw:delta)
                // This is the existing verified cross-frame rebase; review geometry
                // gets the identical transform once. No scene points reach navigation.
                scene.confirmedFrameChange(archive:checkpoint.epoch,anchor:checkpoint.name,
                    frame:localization.reviewFrame(after:checkpoint,in:frame,shift:shift,yaw:delta))
                prefixPath = returnPath + recordedTrace.map(rebase.apply)
                referenceCount = returnRequested ? returnPath.count : 0
                if !returnRequested { writer?.prefixPath = checkpoint.path }
                writer?.rebase = rebase
                localization.rebase(rebase.apply)
                let ref = checkpoint.geoReference ?? geoReference?.rebased(shift:shift,angle:delta)
                binding.restore(settings.recordGNSS ? ref : nil)
                geoReference = binding.reference
                writer?.geoReference = geoReference
                renderPoints = []
                if !returnRequested { nav.distance += checkpoint.distance }
            }
            else if boundArchive==checkpoint.epoch,returnRequested {
                prefixPath=returnPath+Array(prefixPath.dropFirst(referenceCount))
                referenceCount=returnPath.count // never rotate the already-rebased log twice
            }
            if historyGuidanceRequested { coordinateBreakPending=pointCounter>1;boundArchive=checkpoint.epoch }
            localization.message="已恢复原定位点坐标"
            Diagnostics.shared.event("relock",["correction_m":String(length(point-nav.position))])
            nav.velocity = FrameContinuity.rotate(nav.velocity,by:delta)
            nav.relock(point)
            timeline = LocalTimeline()
            modelFusion.reset(calibration:true)
            if returnRequested {
                returnRequested = false
                localization.backtrack(returnPath,selected:explicit)
                if automaticReturnArchive==checkpoint.epoch {
                    confirmedReturnArchive=checkpoint.epoch;mapFrameTime=frame.timestamp
                } else { localization.advance(point) }
            }
            pressure = PressureAid()
            lastPoint = nil
            savedDistance = nav.distance
            lastSave = -.infinity
            remaining = 0
        }
        switch frame.camera.trackingState {
        case .normal: confidence = "Normal"
        case .limited(let reason):
            confidence = "Limited"
            if reason == .relocalizing {
                scene.sealForReview()
                scene.reset()
                localization.resetScan()
            }
            if settings.slamFilterMode == .strict || reason == .relocalizing ||
                (settings.slamFilterMode == .moderate && reason != .insufficientFeatures) {
                releaseVisual()
                return
            }
        default: confidence = "Unavailable"; releaseVisual(); return
        }
        if confirmedReturnArchive != nil {
            mapFrameTime=frame.timestamp
            let facing=bridge.cameraToSession(-enu(c.2))
            mapHeading=hypot(facing.x,facing.y)>0.35 ? NavigationReadout.normalized(atan2(facing.x,facing.y)*180 / .pi) : nil
        }
        arPosition = bridge.cameraToSession(enu(c.3))
        let yawPenalty = min(3,abs(bridge.yawResidual ?? 0)*20)
        let quality = (depthCoverage.map { 0.055-0.035*$0 } ?? 0.032)*(1+yawPenalty)
        nav.visualNoise = quality*(confidence == "Normal" ? 1 : 6)*(1+rotationSpeed*rotationSpeed)
        let continuous = nav.visualReady && frame.timestamp-nav.visualTime<0.12
        let accepted = nav.observe(arPosition,time:frame.timestamp,rejectJumps:settings.enableSLAMCorrection)
        if continuous && !accepted && frame.timestamp == nav.visualTime {
            if historyGuidanceRequested { resetHistoryPass() }
            scene.reset()
            localization.resetScan()
        }
        if accepted && confidence=="Normal" && rotationSpeed<1.6 && !waitingForEndpoint {
            if !hot && !scene.record(frame,origin:nav.visualPosition-arPosition,yaw:bridge.cameraYaw,reduced:limited) {
                localization.resetScan()
                releaseVisual()
                confidence = "对齐中"
                Diagnostics.shared.event("scene.landmark_conflict")
                return
            }
            localization.scan(frame,seconds:scene.window.slam)
            // Opt-in, sparse, local-only. A single valid interior checkpoint
            // is captured per interval, never exceeding the per-route slots. A
            // manual save can replace it. No capture during transit/return.
            if !hot && !limited && journeyCaptureCount < JourneyBookmarks.slots.count && !localization.returning &&
                !usingReturnCamera && !manualReturn && !localization.busy && writer != nil &&
                nav.distance-lastWaypointDistance >= (journeyCaptureCount == 0 ? 20 : 60) && frame.timestamp-waypointAttempt>=30 {
                waypointAttempt = frame.timestamp
                if UserDefaults.standard.bool(forKey:"retainJourneyWaypoints") {
                    saveLocation(finish:false,automatic:true,waypointOnly:true)
                }
            }
        }
        let footFrame = pedestrianFrame(at:frame.timestamp)
        let crediblePose = accepted && confidence=="Normal" && bridge.ready && rotationSpeed<1.6 &&
            !localization.searching && !waitingForEndpoint && abs(bridge.yawResidual ?? 0)<0.22
        // At most one central depth sample for both consumers on a frame.
        lazy var range:Double? = hot ? nil : SceneDepth.centralRange(frame)
        if crediblePose {
            rgbd.registeredARPose(time:frame.timestamp)
            observeRelativeScene(frame,now:now,riding:false) { range }
        } else { resetRelativeScene() }
        if !footFrame || !crediblePose { sceneSpeed = PhoneSceneSpeed(); footStopWitness = FootSceneStopWitness() }
        else if sceneSpeed.wantsFrame(frame.timestamp) {
            let pose = PhoneSceneSpeed.Pose(time:frame.timestamp,point:arPosition,
                forward:bridge.cameraToSession(-enu(c.2)),range:range)
            sceneSpeed.observe(pose,pedestrian:true,tracking:true)
        }
        modelFusion.visual(time:frame.timestamp,point:footFrame && crediblePose ? arPosition : nil)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isRecording, AppSettings.shared.recordGNSS,
              (manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse) else { return }
        let wall = Date(), now = ProcessInfo.processInfo.systemUptime
        if refreshMeasurementClock(uptime:now,wall:wall) {
            publish(.stage)
        }
        let before = phoneSpeed.displayed(at:now)
        var newGround = false
        // A delivered batch may end in an unusable fix. Consume each distinct
        // original sample chronologically; latency is not a new measurement.
        for fix in locations.sorted(by:{ $0.timestamp<$1.timestamp }) {
            let stamp=fix.timestamp.timeIntervalSince1970
            guard let measured=GroundClock.measured(stamp:stamp,wall:wall.timeIntervalSince1970,uptime:now,
                                                    notBefore:acceptLocationUptime) else { continue }
            // Preserve each distinct original system fix before any trajectory decimation.
            if mapAuthorized, stamp>lastMapDeliveredAt {
                lastMapDeliveredAt=stamp
                mapArchive.observeFix(lat:fix.coordinate.latitude,lon:fix.coordinate.longitude,time:stamp,
                                      accuracy:fix.horizontalAccuracy)
                if fix.horizontalAccuracy>0,fix.horizontalAccuracy<=10,CLLocationCoordinate2DIsValid(fix.coordinate) {
                    latestMapFix=fix
                    if !tripMapHasFix { tripMapHasFix=true; publish(.stage) }
                } else { latestMapFix=nil }
            }
            if let sample=GroundObservation.accept(time:stamp,speed:fix.speed,sigma:fix.speedAccuracy,
                course:fix.course,accuracy:fix.courseAccuracy,previous:lastGround,measuredUptime:measured) {
                phoneSpeed.observeLocation(speed:sample.speed,accuracy:sample.speedSigma,time:measured,now:now)
                lastGround=sample; ground=sample; newGround=true
            }
            if (0.0..<50.0).contains(fix.horizontalAccuracy), fix.timestamp>(currentGNSS?.timestamp ?? .distantPast) {
                satellite = SatelliteFix(time:stamp,latitude:fix.coordinate.latitude,
                                         longitude:fix.coordinate.longitude,accuracy:fix.horizontalAccuracy)
                currentGNSS=fix
            }
        }
        if newGround {
            if before != phoneSpeed.displayed(at:now) { publish(.readings) }
            // New, same-speed fixes also renew the real measurement deadline.
            updateLiveActivity(force:false)
        }
    }

    func cancelCalibration() { isCalibrating = false; completion = nil; configureMotion() }

    func triggerManualCalibration(completion: @escaping () -> Void) {
        guard !isRecording else { return }
        self.completion = completion
        calibration = QuietCalibration()
        calibrationProgress = 0
        isCalibrating = true
        configureMotion()
    }

    private func sample(_ data: MotionSample) {
        let time = data.timestamp
        frames += 1
        if fpsTime == 0 { fpsTime = time }
        if time-fpsTime >= 1 {
            debugState.imuFPS = Double(frames)/(time-fpsTime)
            let predictions = modelFusion.shortCount+modelFusion.sequenceCount
            let span = time-fpsTime
            if span>2 { predictionRates.removeAll(keepingCapacity:true) }
            predictionRates.append((span,predictions-lastPredictions))
            if predictionRates.count>4 { predictionRates.removeFirst() }
            debugState.mlFPS = Double(predictionRates.reduce(0) { $0+$1.successes })/predictionRates.reduce(0.0) { $0+$1.elapsed }
            lastPredictions = predictions
            fpsTime = time
            frames = 0
        }
        let ui = time-lastUI >= (backgroundMode ? 0.25 : 0.097)
        guard isRecording || isCalibrating || diagnosticsVisible || ui else { return }
        let accDevice = data.device
        let gyroDevice = data.gyro
        let rotation = data.rotation
        let raw = data.earth
        if ui {
            if isRecording && awake && !backgroundMode { scene.refresh(at:time) }
            lastUI = time
            liveEarthAcc = raw
            debugState.rawAcc = raw
            debugState.rawGyro = gyroDevice
            debugState.compassHeading = data.heading
        }
        if isCalibrating {
            let result = calibration.add(time:time,earth:raw,gyro:gyroDevice,gravity:data.gravity,attitude:rotation)
            if ui { calibrationProgress = calibration.progress }
            if let result {
                let settings = AppSettings.shared
                settings.manualBiasX = result.reference.x
                settings.manualBiasY = result.reference.y
                settings.manualBiasZ = result.reference.z
                UserDefaults.standard.set(try? JSONEncoder().encode(result),forKey:"deviceBiasV2")
                settings.hasDoneRuntimeCalibration = true
                isCalibrating = false
                completion?()
                completion = nil
                configureMotion()
            }
            return
        }
        if !isRecording && diagnosticsVisible {
            if ui { hot = ProcessInfo.processInfo.thermalState.rawValue>=ProcessInfo.ThermalState.serious.rawValue }
            _ = modelFusion.tick(time:time,rotation:rotation,force:data.bodyForce,gyro:gyroDevice,
                specific:data.specificForce,globalRate:data.globalGyro,walking:false,riding:false,
                fix:nil,visual:false,hot:hot,yaw:0,diagnostics:true)
            if ui { updateModelInfo(applied:false) }
            return
        }
        guard isRecording, time >= started, time > nav.last else { return }
        if config == nil || time-lastSettings>0.25 {
            updatePolicy(at:time)
            hot = ProcessInfo.processInfo.thermalState.rawValue>=ProcessInfo.ThermalState.serious.rawValue
            limited = hot || ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        guard let settings = config else { return }
        let (wall,shift) = sessionClock.observe(time)
        let dt = time-nav.last+shift
        if dt>0.2 { bridge.gap();if confirmedReturnArchive != nil { resetHistoryPass() } }
        bridge.push(time:time,attitude:rotation,gyro:gyroDevice)
        sampleCount += 1
        if dt.isFinite { maxDelta = max(maxDelta,dt) }
        if dt>0.2, let previous = lastFrameDate {
            let riding = transit || nav.isRiding || (travelMode == .automatic && mode?.automotive == true && mode?.confidence != .low)
            Diagnostics.shared.event("gap",["duration":String(dt),"vehicle":String(riding),"heading":String(headingFilter.degrees ?? 0)],sync:true)
            burstUntil = time+6
            if dt>=1 {
                beginSteps(from:wall)
                continuity.recover(from:previous,to:wall,riding:riding) { [weak self] meters in
                    guard let self,self.isRecording else { return }
                    self.nav.distance += meters
                    self.recoveredDistance += meters
                    self.totalDistance = self.nav.distance
                    self.updateLiveActivity()
                }
            }
        }
        lastFrameDate = wall
        if dt > 0.2 {
            phoneSpeed.forgetLocal()
            relativeScene = PhoneSceneSpeed()
            sceneSpeed = PhoneSceneSpeed()
            footStopWitness = FootSceneStopWitness()
            footEvidenceUntil = -.infinity
            if dt.isFinite { gap = dt; lastGap = time; lastSave = -.infinity }
            closeStepInterval()
            blindV = .zero
            modelFusion.reset(calibration:dt.isFinite)
            pressure.interrupt(duration:dt)
            stillness = Stillness()
            walkingAlignment.interrupt()
        }
        rotationSpeed = length(gyroDevice)
        if rotationSpeed > 2.8 || length(raw)>12 { shakeUntil = time+0.35 }
        if let fix = currentGNSS,wall.timeIntervalSince(fix.timestamp)>2 {
            currentGNSS = nil
            satellite = nil
        }
        let sessionYaw = geoReference?.sessionYaw ?? 0
        let fix = ground.flatMap { measurement -> GroundObservation? in
            guard let stamp=measurement.measuredUptime, (0.0..<2.0).contains(time-stamp) else { return nil }
            let velocity = measurement.velocity.map { FrameContinuity.rotate($0,by:sessionYaw) }
            return GroundObservation(time:measurement.time,speed:measurement.speed,velocity:velocity,sigma:measurement.sigma,
                                     scalarSigma:measurement.speedSigma,measuredUptime:measurement.measuredUptime)
        }
        let activity = mode.flatMap { $0.confidence != .low && $0.startDate<=wall ? $0 : nil }
        let pedestrian = activity?.walking == true || activity?.running == true
        let cycling = activity?.cycling == true
        let evidence = footfalls.walking(at:wall.timeIntervalSince1970)
        let automatic = classifier.update(time:time,automotive:activity?.automotive == true,
            pedestrian:pedestrian,stationary:activity?.stationary == true,cycling:cycling,
            speed:fix?.speed,stamp:fix?.time,sigma:fix?.speedSigma ?? 2,steps:evidence)
        let riding = travelMode == .automatic ? automatic : transit
        let foot = !riding && (pedestrian || (evidence && !cycling))
        if riding || cycling || activity?.automotive == true { footEvidenceUntil = -.infinity }
        else if foot { footEvidenceUntil = time+5 }
        let walking = !riding && !cycling && (foot || remaining>0)
        let previousRide = nav.isRiding
        let groundFix = !riding && !cycling && (fix?.speed ?? 0)>(activity?.running == true ? 10 : 5) ? nil : fix
        let gps = groundFix?.velocity
        if ui {
            let detected: TravelState = automatic ? .riding : cycling ? .cycling :
                activity?.running == true ? .running : pedestrian || evidence ? .walking :
                phoneSpeed.reading(at:time).source == .stationary ? .stationary : .pending
            if detected != detectedTravel { detectedTravel = detected }
        }
        let visual = nav.visualReady && abs(time-nav.visualTime)<0.12 && confidence=="Normal" && !riding
        let footScene = pedestrianFrame(at:time) ? sceneSpeed.current(at:time) : nil
        let sceneReference = footScene.flatMap { $0.agrees(groundSpeed:fix?.speed,sigma:fix?.speedSigma) ? $0 : nil }
        let alignedYaw = bridge.angle
        let teacher = (nav.isRiding && (nav.outageSeconds>3.5 || nav.reacquiring)) ? nil : groundFix
        let trusted = modelFusion.tick(time:time,rotation:rotation,force:data.bodyForce,gyro:gyroDevice,
            specific:data.specificForce,globalRate:data.globalGyro,walking:walking,riding:riding,fix:teacher,
            visual:visual && sceneReference != nil,hot:hot,yaw:alignedYaw,diagnostics:diagnosticsVisible,
            measuredScene:sceneReference?.velocity)
        let right = MotionAxes.enu(Vector(1,0,0),attitude:rotation)
        let fallback: Double
        if hypot(right.x,right.y)>0.2 {
            fallback = bridge.heading(atan2(-right.y,right.x)*180 / .pi)
        } else {
            let forward = MotionAxes.enu(Vector(0,0,-1),attitude:rotation)
            fallback = headingFilter.degrees ?? bridge.heading(atan2(forward.x,forward.y)*180 / .pi)
        }
        let observedHeading = data.magnetic && data.heading >= 0 ? bridge.heading(data.heading) : fallback
        let gravity = data.gravity
        let heading = headingFilter.update(measured:observedHeading,turn:dot(gravity,gyroDevice),dt:dt,
                                           magnetic:data.heading >= 0 && data.magnetic)
        if let path = pendingManualPath {
            pendingManualPath = nil
            prefixPath = path.map { FrameContinuity.rotate($0,by:-heading * .pi/180) }
            referenceCount = prefixPath.count
            localization.backtrack(prefixPath)
            localization.advance(nav.position)
            Diagnostics.shared.event("retrace.manual",["samples":String(prefixPath.count)])
            publish([.stage,.signal,.readings])
        }
        let angle = heading * .pi/180
        let direction = Vector(sin(angle),cos(angle),0)
        let bias = settings.deviceBias?.earth(rotation) ?? Vector(settings.manualBiasX,settings.manualBiasY,settings.manualBiasZ)
        let base = raw-bias-Vector(settings.driftCompX,settings.driftCompY,0)
        if awake && !backgroundMode && !cameraActive && !usingReturnCamera {
            // DeviceBias.read accepts only a saved, validated body-frame
            // calibration. Manual offsets or an IMU filter's quiet zero are not
            // references. Use the original gravity-aligned motion frame only.
            phoneSpeed.observeDelta(time:time,acceleration:SIMD2(raw.x-bias.x,raw.y-bias.y),
                attitude:rotation.vector,gravityNorm:length(gravity),gyro:rotationSpeed,calibrated:settings.deviceBias != nil)
        } else { phoneSpeed.forgetDelta() }
        if settings.enableAutoAlignment && visual {
            let pace = hypot(nav.visualVelocity.x,nav.visualVelocity.y)
            if !cycling && (0.38...2.6).contains(pace) && rotationSpeed<1.2 && abs(nav.visualVelocity.z)<1.2 {
                if visualWalkSince == nil { visualWalkSince = nav.visualTime }
            } else { visualWalkSince = nil }
            let sustained = nav.visualTime-(visualWalkSince ?? nav.visualTime)>0.65
            walkingAlignment.observe(time:nav.visualTime,point:nav.visualPosition,heading:heading,
                                     rate:rotationSpeed,walking:(walking || sustained) && !nav.stopped)
        } else { visualWalkSince = nil }
        let headingCorrection = walkingAlignment.correction(at:time)
        let yaw = settings.imuYawOffset * .pi/180
        func mapped(_ v: Vector, _ theta: Double) -> Vector {
            let x = v.x*cos(theta)-v.y*sin(theta)
            let y = v.x*sin(theta)+v.y*cos(theta)
            return Vector(settings.imuMirrorX ? -x : x,settings.imuMirrorY ? -y : y,v.z)
        }
        let noCamera = settings.cameraFreeMode && !cameraActive && !usingReturnCamera
        let online = noCamera && settings.cameraFreeLearning
        let mappedAcceleration = mapped(base,yaw+alignedYaw)
        let nominalStep = mapped(direction,yaw)
        if online {
            let facing = data.magnetic && data.heading>=0 ? atan2(nominalStep.x,nominalStep.y)*180 / .pi : nil
            movingCalibration.motion(time:time,acceleration:SIMD2(mappedAcceleration.x,mappedAcceleration.y),
                                     heading:facing,gyro:rotationSpeed,vehicle:riding,mounted:settings.vehicleMounted,
                                     walking:foot,discontinuity:dt>0.2 || shift>0.2)
            if let groundFix, let stamp=groundFix.measuredUptime {
                let planar=groundFix.velocity.map { SIMD2($0.x,$0.y) }
                movingCalibration.reference(stamp:stamp,now:time,velocity:planar,sigma:groundFix.sigma)
            }
        }
        let calibratedInput = movingCalibration.compensated(mappedAcceleration,at:time,enabled:online)
        var step: Vector?
        let constrained = riding || (nav.visualReady && abs(time-nav.visualTime)<0.12)
        stepLedger.setEnabled(!constrained,at:wall)
        if constrained { closeStepInterval() }
        if walking && remaining > 0 && dt <= 0.2 {
            let d = min(remaining,min(5*dt,remaining*dt/max(dt,stepUntil-time+dt)))
            remaining -= d
            if online && settings.enableAutoAlignment {
                step = movingCalibration.stepDirection(nominalStep,at:time)*d
            } else {
                step = mapped(direction,yaw+(settings.enableAutoAlignment ? headingCorrection : 0))*d
            }
        }
        let quiet = stillness.test(base,gyro:gyroDevice,dt:dt,accLimit:settings.zuptThreshold,gyroLimit:settings.zuptGyroThreshold)
        // No camera-free zero from quiet IMU alone. A paused/steady handset
        // cannot establish whether its vehicle is at rest relative to Earth.
        let groundedQuiet = groundFix.map { $0.speed<=0.25 && $0.speedSigma<=0.65 } ?? false
        let elapsed = nav.tick(time:time,acceleration:calibratedInput,gravity:gravity,quiet:quiet,
                               vehicle:riding,walking:walking,gnss:gps,steps:step,
                               altitude:settings.recordBarometer ? pressure.value(at:time) : nil,
                               learn:!noCamera && settings.enableDynamicCalibration,zupt:settings.enableZUPT && (!noCamera || groundedQuiet),
                               damping:Vector(settings.dampingX,settings.dampingY,1),
                               fixTime:groundFix?.time ?? 0,fixSigma:groundFix?.sigma ?? 1,
                               fix:satellite.flatMap { $0.time<=wall.timeIntervalSince1970 ? $0 : nil },learned:trusted,
                               learnedConfidence:modelFusion.confidence,
                               groundSpeed:groundFix?.speed,footActivity:foot,manualVehicle:transit,forceGap:shift>0.2,sessionYaw:sessionYaw,
                               vehicleGyro:gyroDevice,vehicleMounted:settings.vehicleMounted,
                               pressureMotion:settings.recordBarometer && pressure.sustained,resolvedVehicle:riding,
                               groundUptime:groundFix?.measuredUptime,independentStop:groundFix != nil,
                               footSceneStill:sceneReference.map { $0.horizontal<0.05 && abs($0.velocity.z)<0.08 } ?? false,
                               groundedSceneVelocity:sceneReference?.velocity)
        guard elapsed > 0 else { return }
        if nav.usedLearned {
            modelFusion.recordAdoption()
            let selected = modelFusion.choice
            if selected=="RoNIN" || selected=="融合" { debugState.shortApplied += elapsed }
            if selected=="TartanIMU" || selected=="融合" { debugState.sequenceApplied += elapsed }
        }
        if previousRide != nav.isRiding { changedTravel(nav.isRiding) }
        if settings.recordGNSS {
            let stamp = wall.timeIntervalSince1970
            timeline.sample(nav.position,at:stamp)
            if let sat = satellite,sat.time>boundFixTime,sat.time<=stamp,
               let local = timeline.location(at:sat.time) {
                boundFixTime = sat.time
                binding.observe(sat,point:local,now:stamp)
                if geoReference != binding.reference {
                    geoReference = binding.reference
                    writer?.geoReference = geoReference
                }
            }
        }
        if nav.stopped { blindV = .zero }
        else { blindV = (blindV+base*elapsed)*exp(-elapsed) }
        blind += blindV*elapsed
        let source: TrackingSource = nav.usedVisual ? .arkitVIO : step != nil ? .pedometerPDR : nav.usedLearned ? .neuralNR : .imuFallback
        // Select once on the sensor timebase, before persistence/UI throttles.
        // Never relabel a 200 Hz held filter state as an independent VIO sample.
        let footContext = !riding && !cycling && pedestrianFrame(at:time)
        let sceneReading = visual ? sceneReference : nil
        let sceneStop = footStopWitness.evaluate(sceneReading,time:time,footfalls:evidence,
            quiet:quiet,allowed:footContext) && nav.stopped
        let usableScene = sceneReading.flatMap { $0.horizontal>0.08 || sceneStop ? $0 : nil }
        let coastDeadline = nav.coastReadoutDeadline
        let localSpeed = usableScene?.horizontal ?? hypot(nav.velocity.x,nav.velocity.y)
        phoneSpeed.observeLocal(speed:localSpeed,time:usableScene?.time ?? time,riding:riding,
            anchoredCoast:coastDeadline != nil,stopped:nav.stopped,visual:usableScene != nil,
            steps:step != nil,model:nav.usedLearned,pedestrian:footContext,depthAssisted:usableScene?.depthAssisted == true,
            coastDeadline:coastDeadline,verifiedSceneStop:sceneStop)
        let reading = phoneSpeed.reading(at:time)
        let speedMag = reading.speed ?? 0 // nullable evidence is persisted below; 0 alone is not a stop
        uncertainty.observe(time:time,elapsed:elapsed,variance:nav.variance,stopped:nav.stopped)
        let globalPosition = nav.position
        // Absolute travel course is independent of the handset pointing
        // direction. Preserve legacy numeric storage but mark missing bearings.
        let groundCourse:Double? = groundFix.flatMap { sample in
            guard noCamera, sample.sigma<=0.65, sample.speed>0.65, let v=sample.velocity else { return nil }
            return (atan2(v.x,v.y)*180 / .pi+360).truncatingRemainder(dividingBy:360)
        }
        let course = riding ? (nav.vehicleCourse ?? heading) : (groundCourse ?? heading)
        var stepDisp = 0.0
        var hdgChange = 0.0
        if let p = lastPoint {
            stepDisp = length(globalPosition-Vector(p.x,p.y,p.z))
            hdgChange = (course-p.heading+540).truncatingRemainder(dividingBy:360)-180
        }
        let interval = settings.recordingMode == .time ? time-lastSave >= settings.recordIntervalTime : nav.distance-savedDistance >= settings.recordIntervalSpace
        let regular = coordinateBreakPending || recoveredDistance > 0 || gap > 0 || lastPoint == nil || lastPoint?.isZUPTActive != nav.stopped || (interval && (!nav.stopped || time-lastSave >= 2))
        let save = PhoneSpeedArchiveGate.shouldSave(regular:regular,reading:reading,
            lastAvailable:lastPoint?.groundSpeedAvailable,lastSpeed:lastPoint?.speed,lastSource:lastPoint?.groundSpeedSource)
        guard save || ui else { return }
        let bearingStart = (atan2(globalPosition.x,globalPosition.y)*180 / .pi+360).truncatingRemainder(dividingBy:360)
        let distStart = length(globalPosition)
        let residual1s = length(nav.residual)
        let mapAllowed = settings.recordGNSS && mapAuthorized
        // Keep the stored raw fix separate from the fusion engine's coasting state.
        // Keep the general log's historical ≤50m observations; the comparison UI
        // accepts ≤10m and uses their original Core Location acquisition timestamp.
        let mapFix = mapAllowed ? currentGNSS : nil
        var mapStamp = TrackingMapStamp(fixTime:mapFix?.timestamp.timeIntervalSince1970,
            systemUsable:latestMapFix != nil && latestMapFix?.timestamp == mapFix?.timestamp)
        mapStamp.clockEpoch = mapArchive.clockEpoch
        if mapAllowed, let ref=geoReference, let c=ref.coordinate(globalPosition) {
            mapStamp.fused = SIMD2(c.latitude,c.longitude)
            mapStamp.fitAccuracy = ref.accuracy
            mapStamp.aligned = ref.aligned
            let systemPositionFresh=latestMapFix.map { (0..<2).contains(wall.timeIntervalSince($0.timestamp)) } ?? false
            let missingVehicleDirection = riding && nav.vehicleCourse == nil && !systemPositionFresh
            mapStamp.weak = positionUnreliable || time-lastGap < 8 || missingVehicleDirection
        }
        var point = TrackingPoint(
            id: pointCounter,
            timestamp: wall.timeIntervalSince1970,
            source: source,
            x: globalPosition.x, y: globalPosition.y, z: globalPosition.z,
            speed: speedMag,
            heading: course,
            stepDisplacement: stepDisp,
            headingChange: hdgChange,
            distanceFromStart: distStart,
            bearingFromStart: bearingStart,
            cumulativeError: uncertainty.cumulative,
            instantaneousError: uncertainty.lastSecond,
            residual: residual1s,
            accResidual: nav.accelerationResidual,
            isZUPTActive: nav.stopped,
            slamConfidence: confidence,
            recoveredDistance: recoveredDistance>0 ? recoveredDistance : nil,
            gapSeconds: gap > 0 ? gap : nil,
            coordinateBreak:coordinateBreakPending ? true : nil,
            resX: nav.residual.x,
            resY: nav.residual.y,
            latitude: mapFix?.coordinate.latitude,
            longitude: mapFix?.coordinate.longitude,
            gnssAccuracy: mapFix?.horizontalAccuracy,
            mapStamp:mapStamp,
            gnssAltitude: mapFix?.altitude,
            barometerAltitude: settings.recordBarometer ? currentBaroAlt : nil,
            acceleration: settings.recordAcceleration ? accDevice : nil,
            rotationRate: settings.recordAcceleration ? gyroDevice : nil,
            bleDevices: time-lastSave > 1 || Int(time) != Int(lastSave.isFinite ? lastSave : 0) ? bleScanner?.currentDevices : nil
        )
        point.vehicleCourseAvailable = riding ? (nav.vehicleCourse != nil) : nil
        if noCamera { point.referenceHeadingAvailable = riding ? nav.vehicleCourse != nil : (groundCourse != nil || data.magnetic && data.heading>=0) }
        point.groundSpeedAvailable = reading.speed != nil
        point.groundSpeedSource = reading.source.rawValue
        if point.startsNewSegment { mapArchive.split() }
        mapArchive.observeEstimate(point)
        if save {
            coordinateBreakPending=false
            recoveredDistance = 0
            gap = 0
            savedDistance = nav.distance
            lastSave = time
            writer?.append(point,distance:nav.distance)
            lastPoint = point
        }
        pointCounter += 1
        guard ui else { return }
        debugState.alignmentOffset = bridge.timeOffset*1000
        debugState.alignmentConfidence = bridge.timeConfidence
        debugState.alignmentResidual = bridge.yawResidual.map { $0*180 / .pi }
        debugState.walkingConfidence = walkingAlignment.confidence
        debugState.vehicleUncertainty = nav.vehicleUncertainty
        updateModelInfo(applied:nav.usedLearned)
        if !riding && !returnRequested && !localization.searching && canDisplayHistoryGuidance && (!localization.pointGoal || selectedGoalPositionFresh) {
            localization.advance(nav.position)
            if !localization.returning && pendingManualPath==nil {
                manualReturn=false
                if historyGuidanceRequested { finishHistoryReturn() }
            }
        }
        totalDistance = nav.distance
        currentPoint = point
        isZUPTActive = nav.stopped
        motionStateStr = riding ? "Transit" : reading.source == .stationary ? "Stationary" : walking ? "Walking" : "Moving"
        let baseEngine = nav.usedVisual ? "VIO" : step != nil ? "PDR" : groundFix != nil ? "GNSS + INS" : "INS"
        let modelName = modelFusion.choice == "融合" ? "TartanIMU + RoNIN" : L(modelFusion.choice)
        activeEngine = nav.usedLearned ? baseEngine+" + "+modelName : baseEngine
        sensorStatus = !data.magnetic ? "Mag ?" : "ENU"
        navState = nav.stopped ? "ZUPT" : activeEngine
        slamConfidence = confidence
        let depth = depthCoverage.map { LF("LiDAR 置信覆盖 %d%%",Int32($0*100)) } ?? L("视觉惯导")
        interruptedSamples = time-lastGap < 8
        depthLabel = interruptedSamples ? L("采样恢复中") : depth
        debugState.arkitState = L(confidence)
        debugState.arkitPos = arPosition
        debugState.correctedAcc = nav.corrected
        debugState.baroAlt = currentBaroAlt ?? 0
        autoAlignValueDisplay = bridge.angle*180 / .pi
        if awake && !backgroundMode {
            if nav.usedVisual { windowAR.append((time,arPosition)) }
            windowBlind.append((time,blind))
            while let first = windowAR.first,time-first.0>5 { windowAR.removeFirst() }
            while let first = windowBlind.first,time-first.0>5 { windowBlind.removeFirst() }
            chartPoints.append(point)
            if chartPoints.count>180 { chartPoints.removeFirst(16) }
        }
        let previous = renderPoints.last.map { Vector($0.x,$0.y,$0.z) }
        if point.startsNewSegment || (previous.map({ length(globalPosition-$0) >= 0.045 }) ?? true) {
            renderPoints.append(point)
            if renderPoints.count >= 1536 {
                renderPoints = RouteRecovery.reduce(renderPoints,limit:1024) { Vector($0.x,$0.y,$0.z) }
            }
            renderBounds.minZ = min(renderBounds.minZ,point.z)
            renderBounds.maxZ = max(renderBounds.maxZ,point.z)
        }
        let output = refresh.due(time,visible:awake && dashboardVisible && !backgroundMode,
                                 recording:isRecording,limited:limited)
        publish(output)
        report(data,source:source)
        if time-lastLive >= 0.5 {
            lastLive = time
            updateLiveActivity(force:false)
        }
    }
    private var activityStart = Date()
    private var activityUpdate: Task<Void,Never>?
    private var pendingActivityContent: ActivityContent<NavigationReadout>?

    private var cadence = ActivityCadence()

    private func activityPhase(ended: Bool) -> NavigationReadout.Phase {
        if archiveError != nil { return .storage }
        if ended { return .ended }
        if !nav.last.isFinite { return .starting }
        if nav.last-lastGap<3 { return .interrupted }
        if !transit && !nav.isRiding && (localization.searching || waitingForEndpoint) { return .searching }
        if nav.reacquiring || nav.coastExhausted { return .uncertain }
        if nav.outageSeconds>0 { return .coasting }
        if transit || nav.isRiding { return .riding }
        if confidence=="晃动" { return .shaking }
        if cameraActive && confidence != "Interrupted" && !bridge.ready { return .matching }
        if displayedSpeed(at:ProcessInfo.processInfo.systemUptime).source == .stationary { return .still }
        return nav.usedVisual ? .fusion : .inertial
    }

    private func activitySnapshot(ended: Bool = false) -> NavigationReadout {
        let phase = activityPhase(ended:ended)
        let ready = phase != .starting && phase != .interrupted && phase != .searching && phase != .uncertain
        let noCamera = config?.cameraFreeMode == true && !cameraActive
        let currentBearing = noCamera ? currentPoint.flatMap { p -> Double? in
            let age=Date().timeIntervalSince1970-p.timestamp
            return (0..<2).contains(age) ? p.displayedHeading : nil
        } : headingFilter.degrees
        let local = ready ? (nav.isRiding || transit ? nav.vehicleCourse : historyGuidanceRequested ? selectedGoalHeading : currentBearing) : nil
        let heading = local.map { NavigationReadout.normalized($0+(geoReference?.sessionYaw ?? 0)*180 / .pi) }
        let delta = ready ? guidanceTarget.map { $0-nav.position } : nil
        let leg = historyGuidanceRequested && selectedGoalHeading == nil ? nil : NavigationReadout.Leg(delta:delta,localHeading:local)
        let engine = activeEngine == "Pure_IMU" ? "INS" : activeEngine
        let now = ProcessInfo.processInfo.systemUptime, wall = Date()
        let reading = displayedSpeed(at:now)
        let publishSpeed = !ended && phase != .storage && reading.speed != nil
        let expiry = publishSpeed ? phoneSpeed.validUntil(at:now).map { wall.addingTimeInterval($0-now) } : nil
        let measured = publishSpeed ? phoneSpeed.measuredAt(at:now).map { wall.addingTimeInterval($0-now) } : nil
        let motionEnd = NavigationReadout.staleDate(wall:wall,uptime:now,lastSample:nav.last)
        return NavigationReadout(phase:phase,started:activityStart,background:backgroundMode,distance:nav.distance,
            speed:publishSpeed ? (reading.speed ?? 0) : 0,height:nav.position.z,heading:heading,leg:leg,
            transit:transit || nav.isRiding,source:engine,heightUncertain:heightUncertain,
            speedAvailable:publishSpeed,speedEstimated:publishSpeed && reading.source.estimated,
            cameraFeed:cameraFeedPresentation,speedValidUntil:expiry,speedExpired:reading.source == .stale,
            speedMeasuredAt:measured,motionValidUntil:ended ? nil : motionEnd,
            speedFrameLabel:publishSpeed ? reading.source.frameLabel : nil,
            speedMissingReason:!ended ? speedMissingReason(reading) : nil)
    }

    func setActivityEnabled(_ enabled: Bool) {
        if enabled && isRecording { startLiveActivity() }
        else if !enabled { stopLiveActivity() }
    }

    private func startLiveActivity() {
        guard liveActivity == nil, ActivityAuthorizationInfo().areActivitiesEnabled,
              UserDefaults.standard.object(forKey:"liveNavigationEnabled") as? Bool ?? true else { return }
        cadence = ActivityCadence()
        let state = activitySnapshot()
        let wall = Date()
        _ = cadence.accept(state,at:ProcessInfo.processInfo.systemUptime,wall:wall,force:true)
        let payload = ActivityContent(state:state,staleDate:state.snapshotDeadline(at:wall))
        do {
            liveActivity = try Activity.request(attributes:INSActivityAttributes(sessionName:"Raysec"),content:payload,pushType:nil)
        } catch { AppLogger.shared.log(error.localizedDescription,level:.warning) }
    }

    private func updateLiveActivity(force: Bool = true) {
        guard let activity = liveActivity else { return }
        let state = activitySnapshot()
        let wall = Date()
        guard cadence.accept(state,at:ProcessInfo.processInfo.systemUptime,wall:wall,force:force) else { return }
        let payload = ActivityContent(state:state,staleDate:state.snapshotDeadline(at:wall))
        // One in flight and at most one pending, on the engine's main actor.
        // A slow old numeric update must not finish *after* its withdrawal.
        pendingActivityContent = payload
        guard activityUpdate == nil else { return }
        activityUpdate = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.liveActivity?.id == activity.id,
                  let latest = self.pendingActivityContent {
                self.pendingActivityContent = nil
                await activity.update(latest)
            }
            if self?.liveActivity?.id == activity.id { self?.activityUpdate = nil }
        }
    }

    private func stopLiveActivity() {
        guard let activity = liveActivity else { return }
        let inFlight = activityUpdate
        inFlight?.cancel()
        activityUpdate = nil
        pendingActivityContent = nil
        liveActivity = nil
        let payload = ActivityContent(state:activitySnapshot(ended:true),staleDate:nil)
        Task {
            await inFlight?.value
            await activity.end(payload,dismissalPolicy:.immediate)
        }
    }
}

private struct SamplingPolicy {
    let dampingX = AppSettings.shared.dampingX
    let dampingY = AppSettings.shared.dampingY
    let driftCompX = AppSettings.shared.driftCompX
    let driftCompY = AppSettings.shared.driftCompY
    let enableAutoAlignment = AppSettings.shared.enableAutoAlignment
    let enableDynamicCalibration = AppSettings.shared.enableDynamicCalibration
    let cameraFreeMode = AppSettings.shared.coreNavMode == .pureIMU
    let cameraFreeLearning = AppSettings.shared.cameraFreeMovingCalibration
    let enableZUPT = AppSettings.shared.enableZUPT
    let imuMirrorX = AppSettings.shared.imuMirrorX
    let imuMirrorY = AppSettings.shared.imuMirrorY
    let imuYawOffset = AppSettings.shared.imuYawOffset
    let deviceBias = DeviceBias.read(Vector(AppSettings.shared.manualBiasX,AppSettings.shared.manualBiasY,AppSettings.shared.manualBiasZ))
    let vehicleMounted = UserDefaults.standard.bool(forKey:"vehicleMounted")
    let manualBiasX = AppSettings.shared.manualBiasX
    let manualBiasY = AppSettings.shared.manualBiasY
    let manualBiasZ = AppSettings.shared.manualBiasZ
    var axisCalibration: SIMD8<Double> {
        SIMD8(imuYawOffset,imuMirrorX ? 1 : 0,imuMirrorY ? 1 : 0,manualBiasX,manualBiasY,manualBiasZ,driftCompX,driftCompY)
    }
    let recordAcceleration = AppSettings.shared.recordAcceleration
    let recordBarometer = AppSettings.shared.recordBarometer
    let recordGNSS = AppSettings.shared.recordGNSS
    let recordIntervalSpace = AppSettings.shared.recordIntervalSpace
    let recordIntervalTime = AppSettings.shared.recordIntervalTime
    let recordingMode = AppSettings.shared.recordingMode
    let zuptGyroThreshold = AppSettings.shared.zuptGyroThreshold
    let zuptThreshold = AppSettings.shared.zuptThreshold
}

#if DEBUG && targetEnvironment(simulator)
private extension SensorFusionEngine {
    func replayMotion(at time: Double) {
        sample(MotionSample(timestamp:time, heading:359, yaw:0, magnetic:true,
                            rotation:simd_quatd(angle:0,axis:Vector(0,0,1)),
                            device:.zero,gyro:.zero,gravity:Vector(0,0,-1),
                            earth:.zero,globalGyro:.zero,specificForce:Vector(0,0,9.80665),
                            bodyForce:Vector(0,0,9.80665)))
    }

    func recordModeProbe(_ state: String) {
        guard ProcessInfo.processInfo.arguments.contains("--test-controls") else { return }
        let point = nav.position
        let target = localization.target
        let row: [String:Any] = [
            "mode":state, "epoch":epoch.uuidString, "active":isRecording, "returning":localization.returning,
            "distance":nav.distance, "remaining":localization.distanceLeft, "position":[point.x,point.y,point.z],
            "target":target.map { [$0.x,$0.y,$0.z] } ?? []
        ]
        let file = URL.documentsDirectory.appendingPathComponent("mode-probe")
        var data = state == "initial" ? Data() : (try! Data(contentsOf:file))
        data.append(try! JSONSerialization.data(withJSONObject:row))
        data.append(10)
        try! data.write(to:file,options:.atomic)
    }

    func startLifecycleProbe() {
        started = ProcessInfo.processInfo.systemUptime-1
        sessionClock = SessionClock(uptime:started,wall:Date()-1)
        let probePrefix="--interrupt-trip="
        let probeID=ProcessInfo.processInfo.arguments.first { $0.hasPrefix(probePrefix) }
            .flatMap { UUID(uuidString:String($0.dropFirst(probePrefix.count))) }
        let meta = SessionMetadata(startTime:Date()-1,recordingMode:probeID==nil ? "probe" : "interruption-probe",timeInterval:0,spaceInterval:0,
                                   initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
        writer = SessionWriter(meta,format:.json,id:probeID ?? UUID())
        Diagnostics.shared.begin(epoch)
        isRecording = true
        replayMotion(at:started)
        for i in 1...100 {
            let t = started+Double(i)/100
            if i%2==0 { nav.observe(Vector(Double(i)/100,0,0),time:t,rejectJumps:true) }
            replayMotion(at:t)
        }
        precondition(nav.usedVisual && nav.distance>0.95 && nav.distance<1.01)
        localization.backtrack([Vector(-4,0,0),nav.position])
        localization.advance(nav.position)
        precondition(localization.target==Vector(-4,0,0))
        let oldPosition = nav.position, oldDistance = nav.distance, oldHeading = headingFilter.degrees
        let oldWriter = currentArchive
        for mode in [CoreNavMode.pureIMU,.fusion,.pureIMU,.fusion] {
            switchNavMode(to:mode)
            precondition(nav.position==oldPosition && nav.distance==oldDistance && headingFilter.degrees==oldHeading)
            precondition(isRecording && localization.target==Vector(-4,0,0) && currentArchive==oldWriter)
        }
        let settings = AppSettings.shared
        let original = (settings.recordGNSS,settings.recordBarometer,settings.enableZUPT)
        for on in [false,true] {
            settings.recordGNSS = on
            settings.recordBarometer = on
            settings.enableZUPT = on
            changeSensors()
            precondition(config?.recordGNSS == on && config?.recordBarometer == on && config?.enableZUPT == on)
            precondition(ground == nil && currentGNSS == nil && currentBaroAlt == nil)
            precondition(nav.position==oldPosition && nav.distance==oldDistance && headingFilter.degrees==oldHeading)
        }
        settings.recordGNSS = original.0
        settings.recordBarometer = original.1
        settings.enableZUPT = original.2
        changeSensors()
        if let probeID,let archive=writer {
            archive.onError={fatalError($0)}
            archive.flush(nav.distance) { [weak self] in
                // Expose the independently committed source count only to the simulator test.
                let folder=TripArchiveJournal(archive.url).journal
                let chunks=try! FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
                let count=chunks.filter { $0.pathExtension=="chunk" }.reduce(0) { count,url in
                    count+(try! JSONDecoder().decode(TrackingSession.self,from:Data(contentsOf:url))).points.count
                }
                self?.interruptedTripProbe="\(probeID):\(count)"
            }
        } else {
            try! Data("ready".utf8).write(to:URL.documentsDirectory.appendingPathComponent("probe.ready"))
        }
    }

    func finishLifecycleProbe() {
        precondition(isRecording && !nav.usedVisual && !backgroundMode)
        let t = ProcessInfo.processInfo.systemUptime
        let distance = nav.distance
        replayMotion(at:t)
        for i in 1...20 { replayMotion(at:t+Double(i)/100) }
        precondition(headingFilter.degrees==359 && nav.distance==distance && lastGap>=t)
        precondition(localization.returning && localization.target==Vector(-4,0,0))
        toggleBacktrack()
        precondition(!localization.returning && localization.target==nil)
        stopRecording()
    }
}
#endif
