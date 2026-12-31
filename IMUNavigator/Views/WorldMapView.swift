import SwiftUI
import MapKit

struct WorldMapView: View, Equatable {
    let reference: GeoReference?
    let points: [Vector]
    var measurements: [[SIMD2<Double>]] = []
    @State private var preferEstimate = false
    var target: Vector?
    var live = false
    @State private var camera: MapCameraPosition = .automatic

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.target == rhs.target &&
            lhs.live == rhs.live && lhs.points == rhs.points && lhs.measurements == rhs.measurements
    }

    private func coordinate(_ point: Vector) -> CLLocationCoordinate2D? {
        guard let value = reference?.coordinate(point) else { return nil }
        let result = CLLocationCoordinate2D(latitude:value.latitude,longitude:value.longitude)
        return CLLocationCoordinate2DIsValid(result) ? result : nil
    }

    var body: some View {
        let source = PhoneMapSource.resolve(hasFixes:!measurements.isEmpty,hasFit:reference != nil && !points.isEmpty,
                                           preferEstimate:preferEstimate)
        let measured = source == .measured
        let groups: [[CLLocationCoordinate2D]] = measured ? measurements.map { run in
            run.map { CLLocationCoordinate2D(latitude:$0.x,longitude:$0.y) }
        } : source == .estimate ? [points.compactMap(coordinate)] : []
        if let start = groups.first?.first, let end = groups.last?.last {
            VStack(spacing:6) {
                HStack(spacing:8) {
                    if !measurements.isEmpty && reference != nil && !points.isEmpty {
                        Picker("地图轨迹来源",selection:$preferEstimate) {
                            Text("系统定位记录").tag(false)
                            Text("融合估算").tag(true)
                        }.pickerStyle(.menu)
                    } else if measured {
                        Label("系统定位记录",systemImage:"location")
                    } else { Label("融合估算",systemImage:"waveform.path") }
                    if !measured,let reference {
                        Text(L(reference.aligned ? "方向已校准" : "方向估算中"))
                            .foregroundStyle(reference.aligned ? Color.rayAccent : Color.rayWarm)
                    }
                    Spacer(minLength:0)
                    Button {
                        withAnimation { camera = .automatic }
                    } label: {
                        Image(systemName:"viewfinder").frame(width:24,height:24)
                    }.buttonStyle(.glass).accessibilityLabel("显示整条轨迹")
                }.font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                Map(position:$camera,interactionModes:[.pan,.zoom]) {
                    if live { UserAnnotation() }
                    ForEach(groups.indices,id:\.self) { index in
                        let route = groups[index]
                        if route.count>1 {
                            MapPolyline(coordinates:route).stroke(measured ? Color.rayAccent : Color.rayWarm,
                                style:StrokeStyle(lineWidth:4,lineCap:.round,dash:measured ? [] : [7,4]))
                        } else if let single = route.first {
                            Annotation("",coordinate:single) { Circle().fill(Color.rayAccent).frame(width:6,height:6) }
                        }
                    }
                    Marker("起点",systemImage:"flag.fill",coordinate:start).tint(Color.raySelection)
                    Marker(L(measured ? "最近记录点" : "估算终点"),systemImage:"mappin",coordinate:end).tint(Color.rayAction)
                    if source.canShowReturnMarker(alignedReference:reference?.aligned == true,hasDestination:target != nil),
                       let target,let goal = coordinate(target) {
                        Marker("回溯目标（估算）",systemImage:"arrow.uturn.left",coordinate:goal).tint(Color.rayWarm)
                    }
                }
                .mapStyle(.standard(elevation:.flat))
                .onChange(of:measured) { _,_ in camera = .automatic }
                .clipShape(.rect(cornerRadius:20))
            }
        } else {
            ContentUnavailableView("等待有效轨迹",systemImage:"map")
        }
    }

    nonisolated static func systemTrace(_ points:[TrackingPoint]) -> [[SIMD2<Double>]] {
        PhoneMapFix.runs(points.lazy.map { p in
            PhoneMapFix(time:p.timestamp,lat:p.latitude,lon:p.longitude,accuracy:p.gnssAccuracy,
                        gap:(p.gapSeconds ?? 0)>0)
        })
    }
}
