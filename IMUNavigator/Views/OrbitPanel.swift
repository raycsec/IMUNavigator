import SwiftUI
import Combine
import SceneKit
import QuartzCore
import os

nonisolated final class OrbitMeter: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    struct Reading: Sendable {
        let fps: Int
        let triangles: Int
        let points: Int
        let gridStep: Double?
    }

    private struct Window: Sendable {
        var times = [Double](repeating: -.infinity,count:256)
        var cursor = 0
        var triangles = 0
        var points = 0
        var gridStep:Double?
    }

    private let window = OSAllocatedUnfairLock(initialState:Window())

    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        window.withLock { state in
            state.times[state.cursor] = CACurrentMediaTime()
            state.cursor = (state.cursor+1)%state.times.count
        }
    }

    func setMesh(triangles: Int,scale: Double?) {
        let metres=scale.flatMap { OrbitUserCamera.gridMetres(sceneScale:$0) }
        window.withLock { $0.triangles=triangles; $0.gridStep=metres }
    }
    func setPoints(_ count: Int) { window.withLock { $0.points = count } }

    func reading(includeFPS: Bool) -> Reading {
        window.withLock { state in
            let cutoff = CACurrentMediaTime()-1
            let fps = includeFPS ? state.times.reduce(0) { $0 + ($1>cutoff ? 1 : 0) } : 0
            return Reading(fps:fps,triangles:state.triangles,points:state.points,gridStep:state.gridStep)
        }
    }
}

// SwiftUI owns the sampler; SceneKit callbacks never publish view changes.
@MainActor private final class OrbitMeterHolder: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    let meter = OrbitMeter()
}

struct OrbitPanel: View {
    let path: [Vector]
    let hud: Bool
    var destination: Vector? = nil
    var memory: CloudSnapshot? = nil
    var showNavigationReadout=false
    var routePoint:TrackingPoint?=nil
    var north:Double=0
    var localHeading:Double?=nil
    @State private var oneFingerOrbit=false
    @StateObject private var holder = OrbitMeterHolder()
    @State private var follows = false
    @State private var fitRequest:UInt64 = 0
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var verticalSize

    #if DEBUG && targetEnvironment(simulator)
    private static let testProcess = UUID().uuidString
    #endif
    private var sampleProvenance: String {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--audit-orbit-text") {
            return "large=\(textSize >= .xxxLarge);ax=\(textSize.isAccessibilitySize);compact=\(verticalSize == .compact); "
        }
        if args.contains("--preview-resume-cloud") {
            return "process=" + Self.testProcess + ";full=" + String(memory?.fullCount ?? 0) + "; "
        }
        #endif
        return ""
    }

    var body: some View {
        // Three independently measured bands. Neither the SceneKit drawable,
        // Metal's optional developer HUD nor the glass button hit targets can
        // paint or receive a touch in the heading/statistics bands.
        VStack(spacing:0) {
            VStack(spacing:0) {
                if showNavigationReadout {
                    OrbitLegend(point:routePoint,north:north,localHeading:localHeading)
                        .fixedSize(horizontal:false,vertical:true)
                }
                HStack(spacing:6) {
                    Button {
                        oneFingerOrbit.toggle()
                    } label: {
                        Label(L(oneFingerOrbit ? "单指旋转" : "单指平移"),
                              systemImage:oneFingerOrbit ? "rotate.3d" : "hand.draw")
                            .font(.caption.weight(.semibold)).lineLimit(1)
                            .frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(L("切换单指手势"))
                     .accessibilityValue(L(oneFingerOrbit ? "单指旋转" : "单指平移"))
                     .accessibilityIdentifier("orbit.dragMode")
                    Spacer(minLength:2)
                    Button { follows.toggle() } label: {
                        Image(systemName:follows ? "location.fill" : "location").frame(width:44,height:44)
                    }.accessibilityLabel("跟随当前位置").accessibilityValue(L(follows ? "跟随中" : "自由视角"))
                     .accessibilityIdentifier("orbit.follow")
                    Button { follows=false; fitRequest &+= 1 } label: {
                        Image(systemName:"viewfinder").frame(width:44,height:44)
                    }.accessibilityLabel("显示整条轨迹").accessibilityIdentifier("orbit.fit")
                }.buttonStyle(.borderless).padding(.horizontal,12)
            }
            .fixedSize(horizontal:false,vertical:true).layoutPriority(2)
            .frame(maxWidth:.infinity).background(Color.rayCard)
            GeometryReader { geometry in
                SpatialScene(path:path,hud:hud,destination:destination,memory:memory,statistics:holder.meter,
                             following:$follows,fitRequest:fitRequest,singleFingerOrbits:oneFingerOrbit)
                    .frame(width:geometry.size.width,height:geometry.size.height)
            }.clipped()
            OrbitReadings(meter:holder.meter,showFPS:hud,sampleProvenance:sampleProvenance)
                .fixedSize(horizontal:false,vertical:true).layoutPriority(1)
                .background(Color.rayCard)
        }
    }
}

private struct OrbitReadings: View {
    let meter: OrbitMeter
    let showFPS: Bool
    let sampleProvenance: String
    @State private var expanded = false
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        TimelineView(.periodic(from:.now,by:showFPS ? 0.5 : 1)) { _ in
            let data = meter.reading(includeFPS:showFPS)
            HStack(spacing:4) {
                ViewThatFits(in:.horizontal) {
                    row(data,labels:true).fixedSize()
                    row(data,labels:false).fixedSize()
                    row(data,labels:false,compact:true).fixedSize()
                    VStack(alignment:.leading,spacing:3) {
                        if showFPS { metric(.fps,labels:true,value:String(data.fps)) }
                        metric(.triangles,labels:true,value:number(data.triangles,true))
                        metric(.points,labels:true,value:number(data.points,true))
                    }
                }
                .font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
                .frame(maxWidth:.infinity,minHeight:vertical == .compact ? 34 : 40)
                .contentShape(Rectangle())
                .onTapGesture { expanded = true }
                .accessibilityElement(children:.contain)
                Button { expanded = true } label: {
                    Image(systemName:"chevron.up").font(.caption.weight(.semibold))
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("三维渲染统计"))
                .accessibilityValue(sampleProvenance+(showFPS ? "\(data.fps) FPS, " : "")+"\(L("轨迹三角面")) \(data.triangles), \(L("点云点数")) \(data.points)")
                .accessibilityIdentifier("orbit.statistics")
            }
            .padding(.horizontal,12).padding(.bottom,vertical == .compact ? 4 : 6)
        }
        .sheet(isPresented:$expanded) {
            NavigationStack {
                TimelineView(.periodic(from:.now,by:showFPS ? 0.5 : 1)) { _ in
                    let data = meter.reading(includeFPS:showFPS)
                    List {
                        Section {
                            if showFPS { detail("渲染帧率",symbol:"speedometer",value:"\(data.fps) FPS") }
                            detail("参考网格间距",symbol:"grid",value:data.gridStep.map {
                                LF("%.3f 米", $0)
                            } ?? "—")
                            detail("轨迹三角面",symbol:"triangle",value:data.triangles.formatted())
                            detail("点云点数",symbol:"circle.grid.3x3",value:data.points.formatted())
                        } footer: {
                            Text("点数是当前视图实际载入的点，三角面数仅统计轨迹网格。")
                            if showFPS { Text("按需渲染。帧率显示最近一秒实际渲染的帧数。") }
                        }
                        .listRowBackground(Color.rayCard)
                    }
                    .scrollContentBackground(.hidden).background(Color.rayBackground)
                }
                .navigationTitle("三维渲染统计").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("完成") { expanded = false }
                    }
                }
            }
            .tint(Color.rayAccent).presentationDetents([.medium,.large])
            .presentationDragIndicator(.visible)
        }
    }

    private enum Stat: String {
        case fps, triangles, points
        var title:String { switch self { case .fps: "FPS"; case .triangles: L("轨迹三角面"); case .points: L("点云点数") } }
        var symbol:String { switch self { case .fps: "speedometer"; case .triangles: "triangle"; case .points: "circle.grid.3x3" } }
    }
    private func row(_ data: OrbitMeter.Reading, labels: Bool, compact: Bool = false) -> some View {
        HStack(spacing:compact ? 8 : 14) {
            if showFPS { metric(.fps,labels:true,value:String(data.fps)) }
            metric(.triangles,labels:labels,value:number(data.triangles,compact))
            metric(.points,labels:labels,value:number(data.points,compact))
        }
    }

    private func number(_ value: Int, _ compact: Bool) -> String {
        compact ? value.formatted(.number.notation(.compactName)) : value.formatted()
    }

    private func metric(_ stat:Stat, labels:Bool, value:String) -> some View {
        HStack(spacing:4) {
            Image(systemName:stat.symbol).foregroundStyle(Color.rayAccent).accessibilityHidden(true)
            Text(verbatim:value).foregroundStyle(.white).accessibilityLabel(stat.title)
                .accessibilityValue(value).accessibilityIdentifier("orbit.count."+stat.rawValue)
            if labels { Text(verbatim:stat.title).foregroundStyle(Color.rayMuted).accessibilityHidden(true) }
        }
    }

    private func detail(_ title: String, symbol: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim:value).monospacedDigit().foregroundStyle(.white)
        } label: {
            Label(L(title),systemImage:symbol).foregroundStyle(Color.rayAccent)
        }
    }
}
