import SwiftUI
import Combine

private nonisolated struct PlotInput: Sendable {
    struct Key: Equatable, Sendable {
        let size: PlotTransform.XY
        let angle: Double
        let scale: Double?
        let low: Double
        let high: Double
        let count: Int
        let firstTime: Double?
        let lastID: Int?
        let lastTime: Double?
        let last: SIMD3<Double>?
        let previousCount: Int
        let priorStart: SIMD3<Double>?
        let priorEnd: SIMD3<Double>?
        let selectable: Bool
    }
    let key: Key
    let points: [TrackingPoint]
    let previous: [SIMD3<Double>]

    func prepare() -> PlotFrame {
        let route = points.map { PlotGeometry.Sample(SIMD3($0.x,$0.y,$0.z),gap:$0.startsNewSegment) }
        let geometry = PlotGeometry(route:route,past:previous,size:key.size,angle:key.angle,
                                    manualScale:key.scale,low:key.low,high:key.high)
        return PlotFrame(geometry:geometry,points:key.selectable ? points : [])
    }
}

private nonisolated struct PlotFrame: Sendable {
    let geometry: PlotGeometry
    let points: [TrackingPoint]
}

@MainActor private final class PlotPreparation: ObservableObject {
    @Published private(set) var frame: PlotFrame?
    private var work: Task<Void,Never>?
    private var pending: PlotInput?
    private var held: PlotFrame?
    private var interacting = false
    private var epoch = 0

    func submit(_ input:PlotInput) {
        guard input.key.count+input.key.previousCount > 0 else {
            stop()
            frame = nil
            return
        }
        guard work == nil,!interacting else { pending = input; return }
        let generation = epoch
        work = Task.detached(priority:.userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let result = input.prepare()
            guard !Task.isCancelled else { return }
            await self?.finished(result,generation:generation)
        }
    }

    private func finished(_ result:PlotFrame,generation:Int) {
        guard generation == epoch else { return }
        work = nil
        if interacting { held = result; return }
        frame = result
        drain()
    }

    func setInteraction(_ active:Bool) {
        interacting = active
        guard !active else { return }
        if let held,pending == nil { frame = held }
        held = nil
        drain()
    }

    private func drain() {
        guard work == nil,let latest = pending else { return }
        pending = nil
        submit(latest)
    }

    func stop() {
        epoch &+= 1
        work?.cancel()
        work = nil
        pending = nil
        held = nil
        interacting = false
    }
}

struct TrajectoryCanvas: View {
    typealias XY = PlotTransform.XY
    let points: [TrackingPoint]
    let bounds: RenderBounds
    var onPointSelected: ((TrackingPoint) -> Void)? = nil
    var previous: [Vector] = []
    var heading: Double? = nil
    var usesLiveHeading = false
    var northAngle = 0.0
    var hasGeographicAxes = true
    var destination: Vector? = nil
    @AppStorage("autoRotateCanvas") private var followHeading = true
    @StateObject private var preparation = PlotPreparation()
    @State private var manual: PlotTransform?
    @State private var selected: XY?
    @GestureState private var pan = CGSize.zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var rotation: Angle = .zero

    private static let colors: [Color] = [
        Color(red:0.43,green:0.61,blue:0.73),
        Color(red:0.57,green:0.73,blue:0.83),
        Color.rayAccent,
        Color(red:0.90,green:0.95,blue:0.98)
    ]
    private static let palette = (0..<24).map { i -> Color in
        let fraction = Double(i)*3/23
        let base = min(2,Int(fraction))
        return colors[base].mix(with:colors[base+1],by:fraction-Double(base))
    }
    private var bearing: Double? {
        let candidate = usesLiveHeading ? heading : (heading ?? points.last?.displayedHeading)
        return candidate.flatMap { $0.isFinite ? $0 : nil }
    }
    private var interacting: Bool { pan != .zero || magnification != 1 || rotation != .zero }
    private func reset() { manual = nil; selected = nil }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height<190
            let size = XY(max(1,geo.size.width),max(1,geo.size.height-(compact ? 38 : 83)))
            let angle = manual?.angle ?? (followHeading ? bearing.map { -$0 * .pi/180 } ?? northAngle : northAngle)
            let key = PlotInput.Key(size:size,angle:angle,scale:manual?.scale,
                                    low:bounds.minZ,high:bounds.maxZ,count:points.count,firstTime:points.first?.timestamp,
                                    lastID:points.last?.id,lastTime:points.last?.timestamp,
                                    last:points.last.map { SIMD3($0.x,$0.y,$0.z) },
                                    previousCount:previous.count,priorStart:previous.first,priorEnd:previous.last,
                                    selectable:onPointSelected != nil)
            let frame = preparation.frame
            let geometry = frame?.geometry
            let fit = geometry?.fit ?? PlotTransform.fit([],size:size,angle:angle)
            let view = adjusted(manual ?? fit)
            VStack(spacing:0) {
                if !compact { tools(view) }
                plot(view,size:size,geometry:geometry)
                    .frame(width:size.x,height:size.y).clipped()
                    .contentShape(Rectangle())
                    .onTapGesture(count:2) { reset() }
                    .onTapGesture { pos in
                        guard let onPointSelected,let frame else { return }
                        let touch = view.unproject(XY(pos.x,pos.y),size:size)
                        guard let index = frame.geometry.nearest(touch),frame.points.indices.contains(index) else { return }
                        let point = frame.points[index]
                        selected = XY(point.x,point.y)
                        onPointSelected(point)
                    }
                    .gesture(gestures(fit))
                legend(view,low:geometry?.low ?? bounds.minZ,high:geometry?.high ?? bounds.maxZ).frame(height:38)
            }
            .onChange(of:interacting) { _,active in preparation.setInteraction(active) }
            .onChange(of:key,initial:true) { _,next in
                preparation.submit(PlotInput(key:next,points:points,previous:previous))
            }
            .onChange(of:points.first?.timestamp) { _,_ in reset() }
            .onDisappear { preparation.stop() }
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
                    Image(systemName:hasGeographicAxes ? "location.north.fill" : "arrow.up").rotationEffect(.radians(t.angle-northAngle))
                        .foregroundStyle(Color.rayAccent)
                    Text(L(manual != nil ? "自由视角" : followHeading && bearing != nil ? "航向向上" : hasGeographicAxes ? "北向上" : "本地坐标向上"))
                }.frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Color.rayMuted).accessibilityLabel(L(hasGeographicAxes ? "切换航向跟随与北向上" : "切换航向跟随与本地坐标向上"))
            Spacer()
            Text(verbatim:(hasGeographicAxes ? bearing : nil).map { "\(Int(NavigationReadout.normalized($0+northAngle*180 / .pi).rounded())%360)°" } ?? "—").monospacedDigit().foregroundStyle(.secondary)
            Button { reset() } label: {
                Image(systemName:"viewfinder").font(.body).frame(width:44,height:44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Color.rayAccent).accessibilityLabel("显示完整轨迹")
        }.font(.caption.weight(.medium)).padding(.leading,10).frame(height:45)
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
            Text(LF("低 %.1f",low))
            LinearGradient(colors:Self.colors,startPoint:.leading,endPoint:.trailing)
                .frame(minWidth:24,maxWidth:76).frame(height:6).clipShape(Capsule())
            Text(LF("高 %.1f m",high))
        }.font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .padding(.horizontal,12)
    }

    private func plot(_ t:PlotTransform,size:XY,geometry:PlotGeometry?) -> some View {
        let palette = Self.palette
        let selected = self.selected
        let target = destination.map { XY($0.x,$0.y) }
        let headingAngle = bearing.map { t.angle+$0 * .pi/180 }
        return Canvas(rendersAsynchronously:true) { ctx,canvas in
            func project(_ xy:XY) -> CGPoint {
                let s = t.project(xy,size:size)
                return CGPoint(x:s.x,y:s.y)
            }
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
            guard let geometry else { return }
            let center = project(geometry.fit.center)
            let factor = t.scale/geometry.scale
            var lines = ctx
            lines.translateBy(x:center.x,y:center.y)
            lines.rotate(by:.radians(t.angle))
            lines.scaleBy(x:factor,y:factor)
            if let history = geometry.history {
                lines.stroke(Path(history),with:.color(.white.opacity(0.58)),
                             style:StrokeStyle(lineWidth:2/factor,dash:[5/factor,5/factor]))
            }
            let style = StrokeStyle(lineWidth:4.2/factor,lineCap:.round,lineJoin:.round)
            for layer in geometry.layers {
                lines.stroke(Path(layer.path),with:.color(palette[layer.index]),style:style)
            }
            if let start = geometry.start,let flag = ctx.resolveSymbol(id:0) {
                ctx.draw(flag,at:project(start))
            }
            if let end = geometry.end,let arrow = ctx.resolveSymbol(id:headingAngle == nil ? 4 : 1) {
                var pin = ctx
                let p = project(end)
                pin.translateBy(x:p.x,y:p.y)
                if let headingAngle { pin.rotate(by:.radians(headingAngle)) }
                pin.draw(arrow,at:.zero)
            }
            if let target,let pin = ctx.resolveSymbol(id:3) {
                ctx.draw(pin,at:project(target))
            }
            if let selected,let marker = ctx.resolveSymbol(id:2) {
                ctx.draw(marker,at:project(selected))
            }
        } symbols: {
            Image(systemName:"flag.circle.fill").symbolRenderingMode(.palette)
                .foregroundStyle(.black,.white).font(.title2).accessibilityLabel("起点").tag(0)
            Image(systemName:"location.north.circle.fill").symbolRenderingMode(.palette)
                .foregroundStyle(.black,Color.rayAccent).font(.title).accessibilityLabel("当前航向").tag(1)
            Image(systemName:"circle").font(.title).foregroundStyle(.white).shadow(color:.black,radius:2)
                .accessibilityLabel("选中的轨迹点").tag(2)
            Image(systemName:"circle.fill").foregroundStyle(Color.rayAccent)
                .font(.caption).accessibilityLabel("方向不可用").tag(4)
            Image(systemName:"scope").font(.title2.bold()).foregroundStyle(Color.rayWarm).shadow(color:.black,radius:2)
                .accessibilityLabel("回溯目标").tag(3)
        }
        .accessibilityLabel("平面轨迹")
    }
}
