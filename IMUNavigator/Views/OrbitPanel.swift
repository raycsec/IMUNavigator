import SwiftUI
import SceneKit
import QuartzCore
import os

nonisolated final class OrbitMeter: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    struct Reading: Sendable {
        let fps: Int
        let triangles: Int
        let points: Int
    }

    private struct Window: Sendable {
        var times = [Double](repeating: -.infinity,count:256)
        var cursor = 0
        var triangles = 0
        var points = 0
    }

    private let window = OSAllocatedUnfairLock(initialState:Window())

    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        window.withLock { state in
            state.times[state.cursor] = CACurrentMediaTime()
            state.cursor = (state.cursor+1)%state.times.count
        }
    }

    func setTriangles(_ count: Int) { window.withLock { $0.triangles = count } }
    func setPoints(_ count: Int) { window.withLock { $0.points = count } }

    func reading() -> Reading {
        window.withLock { state in
            let cutoff = CACurrentMediaTime()-1
            let fps = state.times.reduce(0) { $0 + ($1>cutoff ? 1 : 0) }
            return Reading(fps:fps,triangles:state.triangles,points:state.points)
        }
    }
}

struct OrbitPanel: View {
    let path: [Vector]
    let hud: Bool
    var destination: Vector? = nil
    var memory: CloudSnapshot? = nil
    @State private var meter: OrbitMeter?
    @State private var follows = false
    @State private var fitRequest:UInt64 = 0

    var body: some View {
        VStack(spacing:0) {
            SpatialScene(path:path,hud:hud,destination:destination,memory:memory,statistics:hud ? meter : nil,
                         following:$follows,fitRequest:fitRequest)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .overlay(alignment:.topTrailing) {
                    HStack(spacing:4) {
                        Button { follows.toggle() } label: {
                            Image(systemName:follows ? "location.fill" : "location").frame(width:36,height:36)
                        }.accessibilityLabel("跟随当前位置").accessibilityValue(L(follows ? "跟随中" : "自由视角"))
                         .accessibilityIdentifier("orbit.follow")
                        Button { follows=false; fitRequest &+= 1 } label: {
                            Image(systemName:"viewfinder").frame(width:36,height:36)
                        }.accessibilityLabel("显示整条轨迹").accessibilityIdentifier("orbit.fit")
                    }.buttonStyle(.glass).padding(6)
                }
            if hud, let meter { OrbitReadings(meter:meter).layoutPriority(1) }
        }
        .onChange(of:hud,initial:true) { _,enabled in
            meter = enabled ? OrbitMeter() : nil
        }
    }
}

private struct OrbitReadings: View {
    let meter: OrbitMeter
    @State private var expanded = false
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        Button { expanded = true } label: {
            TimelineView(.periodic(from:.now,by:0.5)) { _ in
                let data = meter.reading()
                ViewThatFits(in:.horizontal) {
                    row(data,labels:true).fixedSize()
                    row(data,labels:false).fixedSize()
                    row(data,labels:false,compact:true)
                        .font(.caption2.weight(.medium)).minimumScaleFactor(0.7)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                .font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
                .frame(maxWidth:.infinity,minHeight:vertical == .compact ? 34 : 40)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(L("三维渲染统计"))
                .accessibilityValue("\(data.fps) FPS, \(L("轨迹三角面")) \(data.triangles), \(L("点云点数")) \(data.points)")
            }
            .padding(.horizontal,20).padding(.bottom,vertical == .compact ? 7 : 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("orbit.statistics")
        .sheet(isPresented:$expanded) {
            NavigationStack {
                TimelineView(.periodic(from:.now,by:0.5)) { _ in
                    let data = meter.reading()
                    List {
                        Section {
                            detail("渲染帧率",symbol:"speedometer",value:"\(data.fps) FPS")
                            detail("轨迹三角面",symbol:"triangle",value:data.triangles.formatted())
                            detail("点云点数",symbol:"circle.grid.3x3",value:data.points.formatted())
                        } footer: {
                            Text("按需渲染。帧率显示最近一秒实际渲染的帧数。")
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

    private func row(_ data: OrbitMeter.Reading, labels: Bool, compact: Bool = false) -> some View {
        HStack(spacing:compact ? 8 : 14) {
            metric(symbol:"speedometer",title:"FPS",value:String(data.fps))
            metric(symbol:"triangle",title:labels ? L("轨迹三角面") : "",value:number(data.triangles,compact))
            metric(symbol:"circle.grid.3x3",title:labels ? L("点云点数") : "",value:number(data.points,compact))
            Image(systemName:"chevron.up").font(.caption2.weight(.semibold)).foregroundStyle(Color.rayMuted)
        }
    }

    private func number(_ value: Int, _ compact: Bool) -> String {
        compact ? value.formatted(.number.notation(.compactName)) : value.formatted()
    }

    private func metric(symbol: String, title: String, value: String) -> some View {
        HStack(spacing:4) {
            Image(systemName:symbol).foregroundStyle(Color.rayAccent)
            Text(verbatim:value).foregroundStyle(.white)
            if !title.isEmpty { Text(verbatim:title).foregroundStyle(Color.rayMuted) }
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
