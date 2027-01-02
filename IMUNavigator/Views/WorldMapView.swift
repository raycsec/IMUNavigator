import SwiftUI
import MapKit

/// The map does not request location or start its own location session. Current
/// markers and history share the exact same source, coordinate convention and clock.
struct TripWorldMap: View, Equatable {
    let engine: SensorFusionEngine
    let target: Vector?
    let live: Bool
    static func == (lhs:Self,rhs:Self)->Bool {
        lhs.engine === rhs.engine && lhs.target==rhs.target && lhs.live==rhs.live
    }
    var body:some View {
        if live {
            TimelineView(.periodic(from:.now,by:1)) { tick in layers(at:tick.date) }
        } else {
            layers(at:.now)
        }
    }
    private func layers(at time:Date)->some View {
        let allowed = !live || engine.liveMapPermitted
        let goal = allowed && engine.geoReference?.aligned == true ? target.flatMap { engine.geoReference?.coordinate($0) } : nil
        return WorldMapView(data:engine.tripMapSnapshot(),live:live,now:time.timeIntervalSince1970,
                     permitted:allowed,goal:goal.map { SIMD2($0.latitude,$0.longitude) })
    }
}

struct WorldMapView: View {
    let data: TripMapSnapshot
    var live = false
    var now = 0.0
    var permitted = true
    var goal: SIMD2<Double>?
    @State private var camera: MapCameraPosition = .automatic
    @State private var focus = TripMapFocus.overview
    @State private var span: MKCoordinateSpan?

    private func coordinate(_ p:SIMD2<Double>)->CLLocationCoordinate2D {
        // Both lanes supply original WGS84 to MapKit once, including in mainland China.
        .init(latitude:p.x,longitude:p.y)
    }
    private func title(_ choice:TripMapFocus)->String {
        switch choice {
        case .overview: return L("显示整条轨迹")
        case .system: return L(live ? "跟随系统定位" : "查看系统记录终点")
        case .fused: return L(live ? "跟随融合估算" : "查看融合估算终点")
        case .free: return L("自由浏览")
        }
    }
    private var focusCenter:SIMD2<Double>? {
        focus.center(system:data.system,fused:data.fused,live:live,now:now)
    }
    private func center(_ p:SIMD2<Double>, selecting:Bool = false) {
        var region=MKCoordinateRegion(center:coordinate(p),latitudinalMeters:520,longitudinalMeters:520)
        if let span {
            // Leaving a cross-city overview should actually focus on the point.
            // A deliberately closer zoom is retained on subsequent updates.
            region.span = selecting ? .init(latitudeDelta:min(span.latitudeDelta,region.span.latitudeDelta),
                                            longitudeDelta:min(span.longitudeDelta,region.span.longitudeDelta)) : span
        }
        camera = .region(region)
    }
    private func choose(_ choice:TripMapFocus) {
        focus=choice
        if choice == .overview { camera = .automatic }
        else if let c=choice.center(system:data.system,fused:data.fused,live:live,now:now) { center(c,selecting:true) }
    }
    private var controls:some View {
        Menu {
            ForEach([TripMapFocus.overview,.system,.fused],id:\.self) { choice in
                Button { choose(choice) } label: {
                    Label(title(choice),systemImage:focus==choice ? "checkmark" : "viewfinder")
                }
                .disabled(choice != .overview && choice.center(system:data.system,fused:data.fused,live:live,now:now)==nil)
                .accessibilityIdentifier("map.focus."+choice.rawValue)
            }
        } label: {
            VStack(spacing:2) {
                Image(systemName:focus == .overview ? "viewfinder" : focus == .free ? "hand.draw" : "scope")
                Text(verbatim:focus == .system ? L("系统定位记录") : focus == .fused ? L("融合估算") : L("地图视角"))
                    .font(.caption2).lineLimit(1)
            }
        }.buttonStyle(.bordered).accessibilityLabel("地图视角")
            .accessibilityValue(title(focus)).accessibilityIdentifier("map.focus")
    }
    private func info(system:Bool)->String {
        let layer=system ? data.system : data.fused
        guard let t=layer.tip else {
            return L(system ? "暂无有效系统点（≤10 米）" : "暂无地理参照估算点")
        }
        var parts = [String]()
        if live {
            parts.append(L(layer.isCurrent(at:now) ? "当前" : "最近记录点"))
            if !layer.isCurrent(at:now) { parts.append(L("数据已过期")) }
            if (focus == .system && system || focus == .fused && !system) && focusCenter == nil {
                parts.append(L("跟随已暂停"))
            }
        } else { parts.append(L("历史终点")) }
        if let q=t.quality,q.isFinite,q>=0 {
            parts.append(system ? String(format:"±%.1f m",q) : LF("参照 %.1f m",q))
        }
        if !system {
            if t.flags.contains(.retrospective) { parts.append(L("旧记录回算")) }
            if !t.flags.contains(.aligned) { parts.append(L("方向估算中")) }
            if t.flags.contains(.weak) { parts.append(L("位置不稳定")) }
        }
        if t.flags.contains(.logClock) { parts.append(L("记录时间")) }
        parts.append(Date(timeIntervalSince1970:t.time).formatted(date:live ? .omitted : .abbreviated,time:.standard))
        return parts.joined(separator:" · ")
    }
    private func legend(system:Bool)->some View {
        let name=L(system ? "系统定位记录" : "融合估算")
        let value=info(system:system)
        return HStack(spacing:4) {
            Image(systemName:system ? "circle" : "diamond.fill")
                .foregroundStyle(system ? Color.cyan : Color.orange).accessibilityHidden(true)
            Text(verbatim:name).fontWeight(.semibold)
            Text(verbatim:value).foregroundStyle(.secondary)
        }.lineLimit(2).minimumScaleFactor(0.8).font(.caption2)
            .accessibilityElement(children:.ignore).accessibilityLabel(name).accessibilityValue(value)
            .accessibilityIdentifier(system ? "map.legend.system" : "map.legend.fused")
    }

    @ViewBuilder private func pin(system:Bool,current:Bool)->some View {
        // Hollow ring plus smaller diamond: two coincident fixes remain legible.
        if system {
            Circle().stroke(Color.black.opacity(0.75),lineWidth:5)
                .overlay { Circle().stroke(Color.cyan,lineWidth:3) }
                .frame(width:21,height:21).opacity(current ? 1 : 0.8)
        } else {
            Rectangle().fill(Color.orange).overlay { Rectangle().stroke(Color.black,lineWidth:1) }
                .frame(width:8,height:8).rotationEffect(.degrees(45)).opacity(current ? 1 : 0.8)
        }
    }

    @MapContentBuilder private func overlays(_ layer:TripMapLayer, system:Bool)->some MapContent {
        ForEach(layer.runs.indices,id:\.self) { i in
            let run=layer.runs[i]
            if run.count>1 {
                MapPolyline(coordinates:run.map(coordinate)).stroke(system ? Color.cyan : Color.orange,
                    style:StrokeStyle(lineWidth:system ? 5 : 3,lineCap:.round,dash:system ? [] : [7,5]))
            } else if let p=run.first {
                Annotation("",coordinate:coordinate(p)) {
                    Circle().fill(system ? Color.cyan : Color.orange).frame(width:4,height:4)
                }.annotationTitles(.hidden)
            }
        }
    }
    @MapContentBuilder private func endpoint(_ layer:TripMapLayer, system:Bool)->some MapContent {
        if let tip=layer.tip {
            let fresh=live && layer.isCurrent(at:now)
            let label=L(system ? (fresh ? "系统当前位置" : "系统最近记录点") : (fresh ? "融合当前估算点" : "融合最近估算点"))
            Annotation(label,coordinate:coordinate(tip.point)) {
                pin(system:system,current:fresh).accessibilityLabel(label)
            }.annotationTitles(.hidden)
        }
    }
    var body:some View {
        VStack(spacing:3) {
            HStack(spacing:5) {
                VStack(alignment:.leading,spacing:2) { legend(system:true); legend(system:false) }
                Spacer(minLength:0)
                if !data.empty { controls }
            }
            if !permitted {
                ContentUnavailableView("未获定位授权或定位记录已关闭",systemImage:"location.slash")
            } else if data.empty {
                ContentUnavailableView("等待有效轨迹",systemImage:"map")
            } else {
                Map(position:$camera,interactionModes:[.pan,.zoom]) {
                    overlays(data.system,system:true)
                    overlays(data.fused,system:false)
                    endpoint(data.system,system:true)
                    endpoint(data.fused,system:false)
                    if let goal,TripMapLayer.valid(goal) {
                        Marker("回溯目标（估算）",systemImage:"arrow.uturn.left",coordinate:coordinate(goal)).tint(Color.orange)
                    }
                }
                .mapStyle(.standard(elevation:.flat))
                .onMapCameraChange(frequency:.onEnd) { context in span=context.region.span }
                .onChange(of:camera.positionedByUser) { _,user in if user { focus = .free } }
                .onChange(of:focusCenter) { old,p in if old != nil, let p { center(p) } else if let p { center(p,selecting:true) } }
                .clipShape(.rect(cornerRadius:20))
            }
        }
    }
}
