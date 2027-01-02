import AVKit
import Combine
import SwiftUI

extension Notification.Name {
    static let openTripSystemPlayer = Notification.Name("IMUNavigator.openTripSystemPlayer")
    static let closeTripSystemPlayer = Notification.Name("IMUNavigator.closeTripSystemPlayer")
}

struct TripSystemPlayerButton: View {
    var body:some View {
        Button {
            NotificationCenter.default.post(name:.openTripSystemPlayer,object:nil)
        } label: { Label("行程视频画中画",systemImage:"pip.enter") }
        .accessibilityIdentifier("trip.pip.open")
    }
}

/// A display subscriber, never a recording client. Running a trip without
/// this user-opened player has zero media callbacks, timers, or frame copies.
@MainActor private final class TripMediaFeed: ObservableObject {
    private weak var source:SensorFusionEngine?
    private weak var player:TripPiPPlayer?
    private var inForeground = true
    private var nextOpportunity = -Double.infinity
    private var previous:TripPiPFrame?
    private var cachedCloudRevision:UInt64?
    private var cachedCloudCount = -1
    private var cachedBudget = 0
    private var cachedCloud:[SIMD3<Double>] = []
    @Published private(set) var hasContent = false
    @Published private(set) var caption = ""
    @Published private(set) var clock = ""

    func open(source:SensorFusionEngine,player:TripPiPPlayer,foreground:Bool) {
        close()
        self.source=source; self.player=player; inForeground=foreground
        source.tripMediaDidChange = { [weak self] in self?.refresh(force:false) }
        refresh(force:true)
    }
    func retryPreview() { if let previous { player?.receive(previous) } }
    func phase(_ foreground:Bool) { inForeground=foreground; refresh(force:true) }
    func close() {
        source?.tripMediaDidChange=nil; source=nil; player=nil; previous=nil
        cachedCloudRevision=nil;cachedCloud.removeAll(keepingCapacity:false)
        nextOpportunity = -.infinity;hasContent=false;caption="";clock=""
    }

    private func refresh(force:Bool) {
        guard let source,let player else { return }
        let now=ProcessInfo.processInfo.systemUptime
        guard force || now>=nextOpportunity else { return }
        // Paused media is not a reason to render or fetch more content.
        guard player.acceptsNewSourceFrames else { return }
        nextOpportunity=now+0.5
        let ride=source.transit || source.motionStateStr=="Transit"
        let feed:NavigationReadout.CameraFeed = !inForeground && source.isRecording ? .paused : source.cameraFeedPresentation
        let snap=ride ? nil : source.sceneDisplaySnapshot
        let requested=Int(player.renderSize.width)
        let width=requested>0 && requested<=320 ? 320 : requested>0 && requested<=480 ? 480 : 640
        let budget=width*width*1200/(640*640)
        if cachedCloudRevision != snap?.revision || cachedCloudCount != (snap?.points.count ?? 0) || cachedBudget != budget {
            cachedCloudCount=snap?.points.count ?? 0; cachedBudget=budget
            cachedCloudRevision=snap?.revision
            if let snap {
                cachedCloud=TripPiPFrame.sampledIndices(snap.points.count,limit:budget).compactMap { i in
                    let q=snap.points[snap.points.startIndex+i];let p=SIMD3(Double(q.x),Double(q.y),Double(q.z))
                    return TripPiPFrame.finite(p) ? p : nil
                }
            } else { cachedCloud=[] }
        }
        let prefix=source.priorTrace, samples=source.renderPoints
        let count=prefix.count+samples.count
        var path=[TripPiPFrame.Point]();path.reserveCapacity(min(count,480))
        var previousIndex = -1
        for i in TripPiPFrame.sampledIndices(count,limit:width*3/4) {
            let v:SIMD3<Double>
            var gap=previousIndex<0
            if i<prefix.count { v=prefix[i] } else {
                let n=i-prefix.count, p=samples[n]
                v=SIMD3(p.x,p.y,p.z)
                let first=max(0,previousIndex-prefix.count+1)
                if first<=n && samples[first...n].contains(where:{$0.startsNewSegment}) { gap=true }
            }
            if TripPiPFrame.finite(v) { path.append(.init(p:v,gap:gap));previousIndex=i }
            else { previousIndex = -1 }
        }
        let label:String
        if !source.isRecording { label=L("最近路线快照") }
        else if !inForeground { label=L("后台路线 · 点云已暂停") }
        else { label=L(feed.titleKey) }
        // Same decision receipt used by the existing detailed navigation panel.
        // A merely computed candidate (or a historical trip) is not an applied model.
        let routeLabel:String
        switch source.automaticReturnDisplay {
        case .found: routeLabel=source.confirmedHistoryOrdinal.map { LF("上次可信匹配附近：原始记录 #%lld",Int64($0)) } ?? L("已匹配所选历史路线")
        case .waiting: routeLabel=L("正在等待原场景匹配")
        case .notFound: routeLabel=L("未找到可信的当前匹配，自动回溯已暂停")
        case nil: routeLabel=""
        }
        let fusion=source.isRecording ? [source.activeEngine,source.debugState.selectorStatus,routeLabel].filter { !$0.isEmpty }.joined(separator:" · ") : ""
        // Do not emit a stream of heartbeat images or re-stamp a frozen
        // point cloud. A new media frame requires real geometry/status change.
        let geometryChanged=previous?.path != path || previous?.cloud != cachedCloud
        guard geometryChanged || previous?.caption != label || previous?.canvasWidth != width || previous?.fusionReadout != fusion else { return }
        let dateText=geometryChanged ? (source.lastPresentationSampleDate?.formatted(date:.omitted,time:.standard) ?? L("观测时间未知")) : (previous?.clock ?? L("观测时间未知"))
        let frame=TripPiPFrame(path:path,cloud:cachedCloud,caption:label,clock:dateText,canvasWidth:width,fusionReadout:fusion)
        if !frame.hasContent {
            if hasContent { player.reset() }
            hasContent=false;previous=nil;caption=L("等待行程记录");clock="";return
        }
        previous=frame;hasContent=true;caption=label;clock=dateText
        player.receive(frame)
    }
}

struct TripSystemPlayerHost: View {
    @State private var open=false
    var body:some View {
        ZStack { if open { TripSystemPlayerPanel(open:$open) } }
            .onReceive(NotificationCenter.default.publisher(for:.openTripSystemPlayer)) { _ in open=true }
            .onReceive(NotificationCenter.default.publisher(for:.closeTripSystemPlayer)) { _ in open=false }
    }
}

private struct TripSystemPlayerPanel: View {
    @Binding var open:Bool
    @EnvironmentObject private var engine:SensorFusionEngine
    @Environment(\.scenePhase) private var phase
    @StateObject private var player=TripPiPPlayer()
    @StateObject private var feed=TripMediaFeed()

    var body:some View {
        VStack(spacing:4) {
            if open {
                HStack {
                    Label("行程视频画中画",systemImage:"pip").font(.headline)
                    Spacer()
                    Button { dismiss() } label:{ Image(systemName:"xmark.circle.fill").frame(width:36,height:36) }
                        .accessibilityLabel("关闭行程播放器").accessibilityIdentifier("trip.pip.close")
                }
                TripPiPPreview(player:player).aspectRatio(16/9,contentMode:.fit)
                    .background(Color.black).clipShape(.rect(cornerRadius:8))
                    .accessibilityLabel("实时路线播放器预览").accessibilityIdentifier("trip.pip.preview")
                Text(verbatim:feed.hasContent ? feed.caption+" · "+feed.clock : L("等待行程记录"))
                    .font(.caption).accessibilityIdentifier("trip.pip.observation")
                if player.phase == .failed {
                    Button("重试行程视频预览",systemImage:"arrow.clockwise") { player.prepare();feed.retryPreview() }
                        .accessibilityIdentifier("trip.pip.retry")
                } else if player.isActive {
                    Button("结束系统画中画",systemImage:"pip.exit") { player.stop() }
                        .accessibilityIdentifier("trip.pip.stop")
                } else {
                    Button("进入系统画中画",systemImage:"pip.enter") { player.start() }
                        .disabled(!feed.hasContent || !TripPiPPlayer.isSupported || player.framesEnqueued == 0 || player.phase == .starting)
                        .accessibilityIdentifier("trip.pip.start")
                }
                Text(verbatim:player.lastError ?? status).font(.caption2).foregroundStyle(.secondary)
                    .accessibilityIdentifier("trip.pip.state")
                    .accessibilityValue(Text(verbatim:"\(player.phase.rawValue); frames=\(player.framesEnqueued); active=\(player.isActive)"))
            }
        }
        .padding(open ? 10 : 0).frame(maxWidth:open ? 296 : 0)
        .background(.regularMaterial,in:.rect(cornerRadius:14))
        .onAppear { feed.open(source:engine,player:player,foreground:phase == .active) }
        .onChange(of:phase) { _,p in
            if open {
                if p == .background && !player.isActive && player.phase != .starting { dismiss() }
                else { feed.phase(p == .active) }
            }
        }
        .onChange(of:player.renderSize.width) { _,_ in
            if open { feed.phase(phase == .active) }
        }
        .onChange(of:player.isActive) { was,active in
            if was && !active { dismiss() }
        }
        .onDisappear { feed.close();player.reset() }
    }
    private var status:String {
        if !AVPictureInPictureController.isPictureInPictureSupported() { return L("此设备不支持系统画中画") }
        if player.isActive { return L("系统画中画正在显示") }
        if player.phase == .starting { return L("正在请求系统画中画") }
        if !feed.hasContent { return L("仅显示已取得的路线或点云，不会启动采集") }
        return player.isPossible ? L("可进入系统画中画") : L("正在等待系统允许画中画")
    }
    private func dismiss() {
        guard open else { return };feed.close();player.reset();open=false
    }
}
