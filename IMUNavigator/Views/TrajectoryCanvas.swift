import SwiftUI

struct TrajectoryCanvas: View {
    typealias XY = PlotTransform.XY
    let points: [TrackingPoint]
    let bounds: RenderBounds
    var onPointSelected: ((TrackingPoint) -> Void)? = nil
    var previous: [Vector] = []
    var heading: Double? = nil
    var northAngle = 0.0
    @AppStorage("autoRotateCanvas") private var followHeading = true
    @State private var manual: PlotTransform?
    @State private var selected: Int?
    @GestureState private var pan = CGSize.zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var rotation: Angle = .zero

    private static let colors: [Color] = [
        Color(red:0.29,green:0.59,blue:1),
        Color(red:0.16,green:0.93,blue:0.86),
        Color(red:0.84,green:0.94,blue:0.56),
        Color(red:1,green:0.62,blue:0.29)
    ]
    private var bearing: Double { heading ?? points.last?.heading ?? 0 }
    private func reset() { manual = nil; selected = nil }

    var body: some View {
        let past = previous.map { XY($0.x,$0.y) }
        let route = points.map { XY($0.x,$0.y) }
        let low = min(bounds.minZ,previous.lazy.map(\.z).min() ?? bounds.minZ)
        let high = max(bounds.maxZ,previous.lazy.map(\.z).max() ?? bounds.maxZ)
        GeometryReader { geo in
            let compact = geo.size.height<190
            let xy = XY(geo.size.width,max(1,geo.size.height-(compact ? 38 : 83)))
            let auto = PlotTransform.fit(past+route,size:xy,angle:followHeading ? -bearing * .pi/180 : northAngle)
            let view = adjusted(manual ?? auto)
            VStack(spacing:0) {
                if !compact { tools(view) }
                plot(view,size:xy,route:route,past:past,low:low,high:high)
                    .frame(width:xy.x,height:xy.y).clipped()
                    .contentShape(Rectangle())
                    .onTapGesture(count:2) { reset() }
                    .onTapGesture { pos in
                        guard let onPointSelected else { return }
                        let touch = view.unproject(XY(pos.x,pos.y),size:xy)
                        func distance(_ p: TrackingPoint) -> Double { hypot(p.x-touch.x,p.y-touch.y) }
                        guard let nearest = points.min(by:{ distance($0)<distance($1) }) else { return }
                        selected = nearest.id
                        onPointSelected(nearest)
                    }
                    .gesture(gestures(auto))
                legend(view,low:low,high:high).frame(height:38)
            }
        }
    }

    private func adjusted(_ saved: PlotTransform) -> PlotTransform {
        var t = saved
        t.pan += XY(pan.width,pan.height)
        t.scale = min(12000,max(0.00001,t.scale*magnification))
        t.angle += rotation.radians
        return t
    }

    private func gestures(_ fit: PlotTransform) -> some Gesture {
        let move = DragGesture(minimumDistance:6)
            .updating($pan) { value,offset,_ in offset = value.translation }
            .onChanged { _ in if manual == nil { manual = fit } }
            .onEnded { value in
                var t = manual ?? fit
                t.pan += XY(value.translation.width,value.translation.height)
                manual = t
            }
        let pinch = MagnifyGesture()
            .updating($magnification) { value,zoom,_ in zoom = value.magnification }
            .onChanged { _ in if manual == nil { manual = fit } }
            .onEnded { value in
                var t = manual ?? fit
                t.scale = min(12000,max(0.00001,t.scale*value.magnification))
                manual = t
            }
        let turn = RotateGesture()
            .updating($rotation) { value,angle,_ in angle = value.rotation }
            .onChanged { _ in if manual == nil { manual = fit } }
            .onEnded { value in
                var t = manual ?? fit
                t.angle += value.rotation.radians
                manual = t
            }
        return move.simultaneously(with:pinch).simultaneously(with:turn)
    }

    private func tools(_ t: PlotTransform) -> some View {
        HStack(spacing:10) {
            Button {
                followHeading.toggle()
                reset()
            } label: {
                HStack(spacing:7) {
                    Image(systemName:"location.north.fill").rotationEffect(.radians(t.angle-northAngle))
                        .foregroundStyle(.orange)
                    Text(manual != nil ? "自由视角" : followHeading ? "航向向上" : "北向上")
                }.frame(minHeight:30)
            }.buttonStyle(.glass).accessibilityLabel("切换航向跟随与北向上")
            Spacer()
            Text("\(Int(NavigationReadout.normalized(bearing+northAngle*180 / .pi).rounded())%360)°").monospacedDigit().foregroundStyle(.secondary)
            Button { reset() } label: {
                Image(systemName:"viewfinder").frame(width:25,height:30)
            }.buttonStyle(.glass).accessibilityLabel("显示完整轨迹")
        }.font(.caption.bold()).padding(.horizontal,4).frame(height:45)
    }

    private func legend(_ t: PlotTransform,low: Double,high: Double) -> some View {
        let m = t.ruler
        let label = m>=1000 ? String(format:"%g km",m/1000) : m<1 ? String(format:"%g cm",m*100) : String(format:"%g m",m)
        return HStack(spacing:7) {
            VStack(spacing:3) {
                Text(label)
                Canvas { ctx,size in
                    var p = Path()
                    p.move(to:CGPoint(x:1,y:0))
                    p.addLine(to:CGPoint(x:1,y:5))
                    p.addLine(to:CGPoint(x:size.width-1,y:5))
                    p.addLine(to:CGPoint(x:size.width-1,y:0))
                    ctx.stroke(p,with:.color(.white),lineWidth:1.5)
                }.frame(width:m*t.scale+2,height:7)
            }
            Spacer(minLength:4)
            Text("低 \(low,specifier:"%.1f")")
            LinearGradient(colors:Self.colors,startPoint:.leading,endPoint:.trailing)
                .frame(minWidth:24,maxWidth:76).frame(height:6).clipShape(Capsule())
            Text("高 \(high,specifier:"%.1f") m")
        }.font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .padding(.horizontal,12)
    }

    private func plot(_ t: PlotTransform,size: XY,route: [XY],past: [XY],low: Double,high: Double) -> some View {
        func project(_ p: XY) -> CGPoint {
            let q = t.project(p,size:size)
            return CGPoint(x:q.x,y:q.y)
        }
        return ZStack {
            Canvas { ctx,canvas in
                let spacing = t.ruler*t.scale
                let origin = project(.zero)
                var grid = Path()
                for x in stride(from:origin.x.truncatingRemainder(dividingBy:spacing),through:canvas.width,by:spacing) {
                    grid.move(to:CGPoint(x:x,y:0))
                    grid.addLine(to:CGPoint(x:x,y:canvas.height))
                }
                for y in stride(from:origin.y.truncatingRemainder(dividingBy:spacing),through:canvas.height,by:spacing) {
                    grid.move(to:CGPoint(x:0,y:y))
                    grid.addLine(to:CGPoint(x:canvas.width,y:y))
                }
                ctx.stroke(grid,with:.color(.white.opacity(0.075)),lineWidth:0.7)
                if !past.isEmpty {
                    var history = Path()
                    history.addLines(past.map(project))
                    ctx.stroke(history,with:.color(.white.opacity(0.58)),style:StrokeStyle(lineWidth:2,dash:[5,5]))
                }
                guard var last = route.first.map(project) else { return }
                var paths = Array(repeating:Path(),count:24)
                for i in route.indices.dropFirst() {
                    let p = project(route[i])
                    if (points[i].gapSeconds ?? 0)>0 { last = p; continue }
                    if hypot(p.x-last.x,p.y-last.y)<1.25 && i != route.count-1 { continue }
                    let fraction = high-low<0.05 ? 0.33 : min(1,max(0,(points[i].z-low)/(high-low)))
                    let index = Int(fraction*23)
                    paths[index].move(to:last)
                    paths[index].addLine(to:p)
                    last = p
                }
                for (i,path) in paths.enumerated() where !path.isEmpty {
                    let f = Double(i)*3/23
                    let base = min(2,Int(f))
                    let color = Self.colors[base].mix(with:Self.colors[base+1],by:f-Double(base))
                    ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:4.2,lineCap:.round,lineJoin:.round))
                }
            }
            if let start = past.first ?? route.first, past.count+route.count>1 {
                Image(systemName:"flag.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.black,.white).font(.title2).position(project(start)).accessibilityLabel("起点")
            }
            if let end = route.last ?? past.last {
                Image(systemName:"location.north.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.black,.mint).font(.title).shadow(color:.mint.opacity(0.45),radius:7)
                    .rotationEffect(.radians(t.angle+bearing * .pi/180)).position(project(end))
                    .accessibilityLabel("当前航向")
            }
            if let selected,let i = points.firstIndex(where:{ $0.id==selected }) {
                Image(systemName:"scope").font(.title).foregroundStyle(.yellow)
                    .position(project(route[i])).accessibilityLabel("选中的轨迹点")
            }
        }
    }
}
