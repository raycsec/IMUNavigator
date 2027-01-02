import AVKit
import Combine
import SwiftUI

/// Original overview semantics: personal 3D route, same-scene retained cloud,
/// observation time, point count (not the downsampled video draw count), and a
/// truthful interruption label. Only subscribed for the AVKit system handoff.
@MainActor private final class TripMediaFeed: ObservableObject {
    private weak var source:SensorFusionEngine?
    private weak var player:TripPiPPlayer?
    private var nextOpportunity = -Double.infinity
    private var previous:TripPiPFrame?
    private var queued:TripPiPFrame?
    private var worker:Task<Void,Never>?
    private var generation:UInt64=0
    private var nativeInset:TripInsetNative?
    private var cachedGeometry:TripPiPFrame?
    private var cachedPacket:TripInsetPacket?
    private var cachedPlate:TripScenePlate?
    private var lastRenderMethod:String?
    func open(source:SensorFusionEngine,player:TripPiPPlayer) {
        close();self.source=source;self.player=player
        source.tripPreviewFrame = { [weak player] sample,t in player?.presentCameraPreview(sample,exposure:t) }
        source.clearTripPreview = { [weak player] in player?.clearCameraPreview() }
        source.tripMediaDidChange = { [weak self] in self?.refresh(force:false) }
        source.tripCaptureStatusDidChange = { [weak self] in self?.refresh(force:true) }
        player.requestOverview = { [weak self] in self?.refresh(force:true) }
        refresh(force:true)
    }
    func close() {
        player?.clearCameraPreview();source?.tripPreviewFrame=nil;source?.clearTripPreview=nil
        source?.tripMediaDidChange=nil;source?.tripCaptureStatusDidChange=nil;player?.requestOverview=nil;player?.clearOverview()
        source=nil;player=nil;previous=nil;queued=nil
        nativeInset=nil;cachedGeometry=nil;cachedPacket=nil;cachedPlate=nil;lastRenderMethod=nil
        generation &+= 1;worker?.cancel();worker=nil;nextOpportunity = -.infinity
    }
    /// The last immutable plate remains available to AVKit; never retain a
    /// spare renderer and depth target for future GPU work in background.
    func releaseNativeRenderer() {nativeInset=nil}
    private func refresh(force:Bool) {
        guard let source,let player,player.mayPrepareOverview else {return}
        let now=ProcessInfo.processInfo.systemUptime
        guard force || now>=nextOpportunity else {return}
        nextOpportunity=now+(player.acceptsOverview ? 0.5 : 2.0)
        let riding=source.transit || source.motionStateStr == "Transit"
        let cloudOn=(UserDefaults.standard.object(forKey:"tripOverviewCloud") as? Bool) ?? true
        let snap = riding || !cloudOn ? nil : source.sceneDisplaySnapshot
        let width=player.renderWidth, budget=TripPiPPixels.cloudBudget(width)
        let routeLimit=TripPiPPixels.routeBudget(width)
        var points=[SIMD3<Double>](),weights=[Float]()
        if let snap {
            for i in TripPiPFrame.sampledIndices(snap.points.count,limit:budget) {
                let a=snap.points[snap.points.startIndex+i],p=SIMD3(Double(a.x),Double(a.y),Double(a.z))
                if TripPiPFrame.finite(p) { points.append(p);weights.append(a.w) }
            }
        }
        let prefix=source.priorTrace,samples=source.renderPoints,count=prefix.count+samples.count
        var path=[TripPiPFrame.Point]();path.reserveCapacity(min(count,routeLimit))
        var prev = -1
        for i in TripPiPFrame.sampledIndices(count,limit:routeLimit) {
            let v:SIMD3<Double>;var gap=prev<0
            if i<prefix.count {v=prefix[i]} else {
                let n=i-prefix.count,p=samples[n];v=SIMD3(p.x,p.y,p.z)
                if prev<prefix.count && !prefix.isEmpty {gap=true}
                let from=max(0,prev-prefix.count+1)
                if from<=n && samples[from...n].contains(where:{$0.startsNewSegment}) {gap=true}
            }
            if TripPiPFrame.finite(v) {path.append(.init(p:v,gap:gap));prev=i} else {prev = -1}
        }
        let countText = !cloudOn ? L("仅路线") : riding ? L("无车内配准点云") :
            snap.map {LF("已记录 %lld 点",Int64($0.points.count))} ?? L("暂无已记录点云")
        let observed=source.lastPresentationSampleDate
        let stamp=observed?.formatted(date:.omitted,time:.standard) ?? L("观测时间未知")
        let camera=source.cameraFeedPresentation
        let cameraNote = (camera == .interrupted || camera == .paused || camera == .idle) ? L(camera.titleKey) : L("后台路线 · 点云已暂停")
        let frame=TripPiPFrame(path:path,cloud:points,caption:L("最近快照")+" · "+countText,clock:stamp,
                               cloudWeights:weights,canvasWidth:width,fusionReadout:source.capturePiPNote ?? cameraNote)
        guard frame.hasContent else {
            generation &+= 1;worker?.cancel();worker=nil;previous=nil;queued=nil;cachedGeometry=nil;cachedPacket=nil;cachedPlate=nil;player.clearOverview();return
        }
        guard previous != frame else {return}
        previous=frame;queued=frame;drain()
    }
    private func drain() {
        guard worker==nil,let frame=queued else {return}
        queued=nil;let current=generation
        worker=Task { @MainActor [weak self] in
            guard let self else {return}
            let unchanged=self.cachedGeometry.map { $0.canvasWidth==frame.canvasWidth && $0.path==frame.path &&
                $0.cloud==frame.cloud && $0.cloudWeights==frame.cloudWeights } ?? false
            let packet:TripInsetPacket
            if unchanged,let cached=self.cachedPacket {packet=cached}
            else {
                let work=Task.detached(priority:.utility) { TripInsetPacket(frame) }
                packet=await withTaskCancellationHandler {await work.value} onCancel:{work.cancel()}
                guard self.generation==current,!Task.isCancelled else {return}
                self.cachedGeometry=frame;self.cachedPacket=packet;self.cachedPlate=nil
            }
            if self.cachedPlate==nil,self.player?.mayRenderNativeOverview==true {
                if self.nativeInset==nil {self.nativeInset=TripInsetNative()}
                let result=await self.nativeInset?.render(packet) { [weak self] in
                    self?.generation==current && self?.player?.mayRenderNativeOverview==true
                }
                guard self.generation==current,!Task.isCancelled else {return}
                self.cachedPlate=result
            }
            let plate=self.cachedPlate
            let render=Task.detached(priority:.utility) {
                try? TripImmutableSample(TripPiPRenderer.makeSample(frame,presentation:CMClockGetTime(CMClockGetHostTimeClock()),packet:packet,plate:plate))
            }
            let result=await withTaskCancellationHandler {await render.value} onCancel:{render.cancel()}
            guard self.generation==current,!Task.isCancelled else {return}
            self.worker=nil
            if self.queued == nil,let result {
                let method=plate != nil ? "originalSceneKitPlate" : "cpuSharedInsetProjection"
                let rendition="\(method)/\(frame.canvasWidth)"
                if rendition != self.lastRenderMethod {
                    self.lastRenderMethod=rendition
                    Diagnostics.shared.event("pip.overview.rendition",["method":method,"width":String(packet.width),
                        "viewportHeight":String(packet.height),"sampleWidth":String(frame.canvasWidth),
                        "sampleHeight":String(TripPiPPixels.height(frame.canvasWidth)),
                        "pathSamples":String(packet.path.count),"displayPoints":String(packet.points.count)])
                }
                self.player?.stageOverview(result.value,nativeInset:plate != nil)
            }
            self.drain()
        }
    }
}

/// Supplies a scene-owned coordinator; the modifier adds no view or overlay.
struct TripSystemPlayerHost: ViewModifier {
    @Binding var selection:Int
    @EnvironmentObject private var engine:SensorFusionEngine
    @Environment(\.scenePhase) private var phase
    @AppStorage("tripAutoSystemPiP") private var enabled=true
    @AppStorage("tripPiPCameraPreview") private var cameraPreview=false
    @StateObject private var player=TripPiPPlayer()
    @StateObject private var feed=TripMediaFeed()
    @State private var recording=false
    init(selection:Binding<Int>) { _selection=selection }
    func body(content:Content)->some View {
        content
            .environment(\.tripPiPSource,enabled && recording && selection==0 && TripPiPPlayer.supported ? player : nil)
            .environment(\.tripPiPStatusKey,player.lastOutcomeReason)
            .environment(\.tripPiPReceipt,receipt)
            .onChange(of:engine.isRecording,initial:true) { _,live in
                if live != recording {recording=live}
                configure(live)
            }
            .onChange(of:enabled){_,_ in configure(recording)}
            .onChange(of:cameraPreview) {_,_ in engine.refreshTripPreviewConsent()}
            .onChange(of:selection){_,_ in configure(recording)}
            .onChange(of:phase){_,next in
                if next == .background {feed.releaseNativeRenderer();player.reachedBackground()}
                if next == .active {player.reachedForeground()}
            }
            .onDisappear {feed.close();player.tearDown()}
    }
    private var receipt:String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--audit-system-pip") {
            return "scene=\(player.auditSceneID.uuidString); supported=\(TripPiPPlayer.supported); primary=\(player.everPlayedPrimary); backgrounds=\(player.actualBackgrounds); nativeStarts=\(player.actualStarts); originalInset=\(player.stagedOriginalInset)"
        }
        #endif
        return ""
    }
    private func configure(_ live:Bool) {
        let source=engine
        player.captureEvent={ [weak source] event in
            switch event {
            case .willStart: source?.tripPiPCaptureWillStart()
            case .didStart: source?.tripPiPCaptureDidStart()
            case .ended: source?.tripPiPCaptureEnded()
            }
        }
        player.configure(enabled:enabled,recording:live,navigation:selection==0)
        let selected=$selection
        player.restoreNavigation={ selected.wrappedValue=0 }
        if enabled && live && selection==0 && TripPiPPlayer.supported {feed.open(source:engine,player:player)}
        else {feed.close()}
    }
}

struct TripAutoPiPSetting: View {
    @AppStorage("tripAutoSystemPiP") private var enabled=true
    @AppStorage("tripPiPCameraPreview") private var cameraPreview=false
    // The Settings tab may also be presented alone in preview/test hosts.
    @Environment(\.tripPiPStatusKey) private var presentation
    @Environment(\.tripPiPReceipt) private var receipt
    #if DEBUG && targetEnvironment(simulator)
    @State private var probe = SettingTouchProbe()
    private var auditTouch: Bool { ProcessInfo.processInfo.arguments.contains("--audit-pip-switch-touch") }
    #endif
    var body:some View {
        Section {
            NativeSettingToggle("后台自动画中画", systemImage: "pip", isOn: $enabled, identifier: "settings.tripAutoPiP")
                #if DEBUG && targetEnvironment(simulator)
                .environment(\.settingTouchProbe, auditTouch ? probe : nil)
                #endif
            if enabled {
                NativeSettingToggle("在画中画中显示实时相机",systemImage:"camera",isOn:$cameraPreview,identifier:"settings.tripPiPCameraPreview")
            }
        } footer: {
            #if DEBUG && targetEnvironment(simulator)
            if auditTouch {
                // Only this footer refreshes; the switch's real accessibility
                // name, value, frame, focus and gesture path are untouched.
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    footer([receipt, probe.record].filter { !$0.isEmpty }.joined(separator: "; "))
                }
            } else { footer(receipt) }
            #else
            footer(receipt)
            #endif
        }
    }
    private func footer(_ value: String) -> some View {
        Text(verbatim:note).accessibilityIdentifier("settings.tripAutoPiP.note")
            .accessibilityValue(Text(verbatim:value))
    }
    private var note:String {
        guard enabled else {return L("已关闭自动画中画，使用常规后台导航")}
        guard TripPiPPlayer.supported else {return L("此设备不支持系统画中画")}
        return presentation ?? L(cameraPreview
            ? "仅在已授权、系统允许且小窗可见时预览本机相机。中断时显示行程；相机图像不保存。"
            : "离开实时三维或相机导航时由系统决定是否打开行程小窗。未开启相机预览；播放控件由 iOS 管理。")
    }
}
private struct TripPiPReceiptKey:EnvironmentKey {static let defaultValue=""}
private struct TripPiPStatusKey:EnvironmentKey {static let defaultValue:String?=nil}
extension EnvironmentValues {
    var tripPiPReceipt:String {
        get {self[TripPiPReceiptKey.self]}
        set {self[TripPiPReceiptKey.self]=newValue}
    }
    var tripPiPStatusKey:String? {
        get {self[TripPiPStatusKey.self]}
        set {self[TripPiPStatusKey.self]=newValue}
    }
}

/// Adds no foreground UI. Production controls retain their normal VoiceOver
/// semantics; only the opt-in UI harness can read observed rendering receipts.
struct TripInsetDiagnosticReceipt:ViewModifier {
    @Environment(\.tripPiPReceipt) private var receipt
    @ViewBuilder func body(content:Content)->some View {
        #if DEBUG
        if !receipt.isEmpty {content.accessibilityValue(Text(verbatim:receipt))} else {content}
        #else
        content
        #endif
    }
}
