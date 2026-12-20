import SwiftUI
import MapKit

struct WorldMapView: View, Equatable {
    let reference: GeoReference
    let points: [Vector]
    var target: Vector?
    var live = false
    @State private var camera: MapCameraPosition = .automatic

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.target == rhs.target &&
            lhs.live == rhs.live && lhs.points == rhs.points
    }

    private func coordinate(_ point: Vector) -> CLLocationCoordinate2D? {
        guard let value = reference.coordinate(point) else { return nil }
        let result = CLLocationCoordinate2D(latitude:value.latitude,longitude:value.longitude)
        return CLLocationCoordinate2DIsValid(result) ? result : nil
    }

    var body: some View {
        let route = points.compactMap(coordinate)
        if let start = route.first, let end = route.last {
            VStack(spacing:8) {
                HStack(spacing:10) {
                    Label("GNSS ±\(reference.accuracy, specifier:"%.0f") m",systemImage:"scope")
                    Text(L(reference.aligned ? "方向已校准" : "方向估算中"))
                        .foregroundStyle(reference.aligned ? Color.rayAccent : Color.rayWarm)
                    Spacer(minLength:0)
                    Button {
                        withAnimation { camera = .automatic }
                    } label: {
                        Image(systemName:"viewfinder").frame(width:24,height:24)
                    }.buttonStyle(.glass).accessibilityLabel("显示整条轨迹")
                }.font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                Map(position:$camera,interactionModes:[.pan,.zoom]) {
                    if route.count>1 {
                        MapPolyline(coordinates:route).stroke(Color.rayAccent,lineWidth:4)
                        Marker("起点",systemImage:"flag.fill",coordinate:start).tint(Color.raySelection)
                    }
                    Marker(L(live ? "当前位置" : "终点"),systemImage:"mappin",coordinate:end).tint(Color.rayAction)
                    if let target,let goal = coordinate(target) {
                        Marker("回溯目标",systemImage:"arrow.uturn.left",coordinate:goal).tint(Color.rayWarm)
                    }
                }
                .mapStyle(.standard(elevation:.flat))
                .clipShape(.rect(cornerRadius:20))
            }
        } else {
            ContentUnavailableView("等待有效轨迹",systemImage:"map")
        }
    }
}
