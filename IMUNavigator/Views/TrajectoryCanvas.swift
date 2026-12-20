import SwiftUI
import simd

struct VisualEffectView: UIViewRepresentable {
    var effect: UIVisualEffect?
    
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: effect)
        view.isUserInteractionEnabled = false
        return view
    }
    
    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = effect
    }
}

struct TrajectoryCanvas: View {
    var points: [TrackingPoint]
    var bounds: RenderBounds
    var onPointSelected: ((TrackingPoint) -> Void)? = nil
    
    @AppStorage("autoRotateCanvas") var autoRotateCanvas: Bool = true
    
    @State private var isAutoTracking: Bool = true
    @State private var zoomLevelIndex: Int = 1
    let zoomLevels: [CGFloat] = [0.5, 1.0, 1.5]
    
    @State private var frozenCenter: CGPoint = .zero
    @State private var frozenScale: CGFloat = 1.0
    @State private var frozenRotation: Angle = .zero
    
    @State private var screenPan: CGSize = .zero
    @State private var activePan: CGSize = .zero
    @State private var manualZoom: CGFloat = 1.0
    @State private var manualRotationAdd: Angle = .zero
    @State private var selectedPointID: Int? = nil
    
    func colorForAlt(_ z: Double, minZ: Double, maxZ: Double) -> Color {
        let range = max(maxZ - minZ, 0.1); let norm = (z - minZ) / range
        if norm < 0.5 { let f = norm * 2.0; return Color(red: 0, green: f, blue: 1.0 - f) }
        else { let f = (norm - 0.5) * 2.0; return Color(red: f, green: 1.0 - f, blue: 0) }
    }
    
    var body: some View {
        GeometryReader { geometry in
            let autoCenter = bounds.center
            let autoBaseScale = min(geometry.size.width, geometry.size.height) / bounds.maxRange * 0.8
            let autoScale = autoBaseScale * zoomLevels[zoomLevelIndex]
            let autoRotation = autoRotateCanvas ? Angle.degrees(-(points.last?.heading ?? 0)) : .zero
            
            let currentCenter = isAutoTracking ? autoCenter : frozenCenter
            let currentScale = (isAutoTracking ? autoScale : frozenScale) * manualZoom
            let currentRotation = (isAutoTracking ? autoRotation : frozenRotation) + manualRotationAdd
            
            let totalPanX = isAutoTracking ? 0 : screenPan.width + activePan.width
            let totalPanY = isAutoTracking ? 0 : screenPan.height + activePan.height
            
            let screenPoint: (TrackingPoint) -> CGPoint = { point in
                let x = (point.x-currentCenter.x)*currentScale
                let y = -(point.y-currentCenter.y)*currentScale
                let a = currentRotation.radians
                let originX = geometry.size.width/2+totalPanX
                let originY = geometry.size.height/2+totalPanY
                return CGPoint(x:originX+x*cos(a)-y*sin(a),y:originY+x*sin(a)+y*cos(a))
            }
            let freeze = {
                if isAutoTracking {
                    frozenCenter = autoCenter; frozenScale = autoScale; frozenRotation = autoRotation
                    screenPan = .zero; activePan = .zero; manualZoom = 1.0; manualRotationAdd = .zero
                    isAutoTracking = false
                }
            }
            
            let panGesture = DragGesture().onChanged { val in freeze(); activePan = val.translation }.onEnded { val in screenPan.width += val.translation.width; screenPan.height += val.translation.height; activePan = .zero }
            let zoomGesture = MagnificationGesture().onChanged { val in freeze(); manualZoom = val }.onEnded { val in frozenScale *= val; manualZoom = 1.0 }
            let rotGesture = RotationGesture().onChanged { val in freeze(); manualRotationAdd = val }.onEnded { val in frozenRotation += val; manualRotationAdd = .zero }
            
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    guard !points.isEmpty else { return }
                    context.translateBy(x: size.width/2 + totalPanX, y: size.height/2 + totalPanY)
                    context.rotate(by: currentRotation)
                    context.scaleBy(x: currentScale, y: -currentScale)
                    context.translateBy(x: -currentCenter.x, y: -currentCenter.y)
                    
                    let pixelThreshold: CGFloat = 2.0
                    var lastDrawnIndex = 0
                    
                    for i in 1..<points.count {
                        let p1 = points[lastDrawnIndex]
                        let p2 = points[i]
                        
                        let physicalDist = hypot(p2.x - p1.x, p2.y - p1.y)
                        let pixelDist = CGFloat(physicalDist) * currentScale
                        
                        if pixelDist >= pixelThreshold || i == points.count - 1 || p2.id == selectedPointID {
                            var path = Path()
                            path.move(to: CGPoint(x: p1.x, y: p1.y))
                            path.addLine(to: CGPoint(x: p2.x, y: p2.y))
                            context.stroke(path, with: .color(colorForAlt(p2.z, minZ: bounds.minZ, maxZ: bounds.maxZ)), lineWidth: 2 / currentScale)
                            lastDrawnIndex = i
                        }
                    }
                    
                }
                .onTapGesture { location in
                    guard onPointSelected != nil else { return }
                    let cx = Double(geometry.size.width/2 + totalPanX); let cy = Double(geometry.size.height/2 + totalPanY)
                    let dx = Double(location.x) - cx; let dy = Double(location.y) - cy; let angle = -currentRotation.radians
                    let rdx = dx * cos(angle) - dy * sin(angle); let rdy = dx * sin(angle) + dy * cos(angle)
                    let worldX = rdx / Double(currentScale) + Double(currentCenter.x); let worldY = rdy / Double(-currentScale) + Double(currentCenter.y)
                    if let closest = points.min(by: { hypot($0.x - worldX, $0.y - worldY) < hypot($1.x - worldX, $1.y - worldY) }) { selectedPointID = closest.id; onPointSelected?(closest) }
                }
                
                Group {
                    if let first = points.first, points.count>1 {
                        Image(systemName:"flag.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.black,.mint)
                            .font(.title3).position(screenPoint(first)).accessibilityLabel("起点")
                    }
                    if let last = points.last {
                        Image(systemName:"location.north.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white,.teal)
                            .font(.title).rotationEffect(currentRotation + .degrees(last.heading))
                            .position(screenPoint(last)).accessibilityLabel("终点航向")
                    }
                    if let selected = points.first(where:{ $0.id==selectedPointID }) {
                        Image(systemName:"scope").foregroundStyle(.yellow).font(.title)
                            .position(screenPoint(selected)).accessibilityLabel("选中的轨迹点")
                    }
                }.allowsHitTesting(false).shadow(radius:2)

                VStack(alignment: .leading, spacing: 12) {
                    Button(action: { if isAutoTracking { zoomLevelIndex = (zoomLevelIndex + 1) % zoomLevels.count } else { isAutoTracking = true; zoomLevelIndex = 1 } }) {
                        HStack { Image(systemName: isAutoTracking ? "lock.fill" : "lock.open.fill"); Text(isAutoTracking ? "Zoom: \(zoomLevels[zoomLevelIndex], specifier: "%.1f")x" : "Restore Auto") }.font(.caption).padding(8).background(VisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))).cornerRadius(8)
                    }.buttonStyle(.plain)
                    
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .bottom, spacing: 4) { Rectangle().frame(width: 2, height: 40).foregroundColor(.secondary); Text("\(40 / currentScale, specifier: "%.1f")m").font(.caption2).foregroundColor(.secondary) }
                        if !points.isEmpty { HStack(spacing: 4) { LinearGradient(gradient: Gradient(colors: [.red, .green, .blue]), startPoint: .top, endPoint: .bottom).frame(width: 4, height: 60).cornerRadius(2); VStack(alignment: .leading) { Text("\(bounds.maxZ, specifier: "%.1f")").font(.system(size: 8)).foregroundColor(.secondary); Spacer(); Text("\(bounds.minZ, specifier: "%.1f")").font(.system(size: 8)).foregroundColor(.secondary) } }.frame(height: 60) }
                    }.padding(.leading, 8)
                }.padding(8)
                
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName:"location.north.fill")
                            .foregroundStyle(.red).rotationEffect(currentRotation)
                            .frame(width:36,height:36).glassEffect().padding(8)
                            .accessibilityLabel("北方")
                    }
                }
            }
            .clipped()
            .gesture(panGesture.simultaneously(with: zoomGesture).simultaneously(with: rotGesture))
        }
    }
}
