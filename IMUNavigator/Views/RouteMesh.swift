import Foundation
#if canImport(simd)
import simd
#else
// The same display geometry can be exercised on a Swift-only CI host.
private nonisolated func dot<T:SIMDScalar & BinaryFloatingPoint>(_ a:SIMD3<T>,_ b:SIMD3<T>)->T {(a*b).sum()}
private nonisolated func length_squared<T:SIMDScalar & BinaryFloatingPoint>(_ p:SIMD3<T>)->T { dot(p,p) }
private nonisolated func length_squared(_ p:SIMD2<Float>)->Float { (p*p).sum() }
private nonisolated func length<T:SIMDScalar & BinaryFloatingPoint>(_ p:SIMD3<T>)->T { length_squared(p).squareRoot() }
private nonisolated func normalize(_ p:SIMD3<Float>)->SIMD3<Float> { p/length(p) }
private nonisolated func cross(_ a:SIMD3<Float>,_ b:SIMD3<Float>)->SIMD3<Float> {
    SIMD3(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
}
private nonisolated func simd_min(_ a:SIMD3<Double>,_ b:SIMD3<Double>)->SIMD3<Double> {a.replacing(with:b,where:b .< a)}
private nonisolated func simd_max(_ a:SIMD3<Double>,_ b:SIMD3<Double>)->SIMD3<Double> {a.replacing(with:b,where:b .> a)}
#endif

/// Frozen display camera. All quantities are in the normalized orbit scene,
/// not in navigation coordinates. Limit clipping to pixels the panel can show.
nonisolated struct OrbitViewport: Equatable, Sendable {
    typealias P = SIMD3<Float>
    let eye, right, up, back: P
    let tanX, tanY: Float
    let width, height: Int
    static let near:Float = 0.005
    static let far:Float = 256

    func local(_ scene:P) -> P {
        let v=scene-eye
        return P(dot(v,right),dot(v,up),-dot(v,back))
    }
    func pixel(_ v:P) -> SIMD2<Float> {
        SIMD2((v.x/(v.z*tanX)+1)*Float(width)*0.5,(v.y/(v.z*tanY)+1)*Float(height)*0.5)
    }
    func visible(_ v:P) -> Bool {
        v.z>=Self.near && v.z<=Self.far && abs(v.x)<=v.z*tanX && abs(v.y)<=v.z*tanY
    }
    // Exact linear clipping handles a segment with both endpoints offscreen.
    func clip(_ a:P,_ b:P) -> (Float,Float)? {
        let x=local(a), y=local(b)
        var lo:Float=0, hi:Float=1
        func bound(_ i:Float,_ j:Float) -> Bool {
            if i<0 && j<0 { return false }
            if i<0 { lo=max(lo,i/(i-j)) }
            if j<0 { hi=min(hi,i/(i-j)) }
            return lo<=hi
        }
        guard bound(x.z-Self.near,y.z-Self.near),bound(Self.far-x.z,Self.far-y.z),
              bound(x.z*tanX+x.x,y.z*tanX+y.x),bound(x.z*tanX-x.x,y.z*tanX-y.x),
              bound(x.z*tanY+x.y,y.z*tanY+y.y),bound(x.z*tanY-x.y,y.z*tanY-y.y) else { return nil }
        return (lo,hi)
    }
}

nonisolated struct RouteMesh: Sendable {
    typealias Position = SIMD3<Float>
    typealias Sample = SIMD3<Double>
    let start: Position
    let end: Position
    let floor: Float
    let vertices: Data
    let colors: Data
    let faces: Data
    let guides: Data
    let hasRoute: Bool
    let center: Sample
    let scale: Double

    func project(_ point: Sample) -> Position? {
        let value = (point-center)*scale
        guard hasRoute, length_squared(value)<4 else { return nil }
        return Position(Float(value.x),Float(value.z),Float(-value.y))
    }

    private static func data<T>(_ values: [T]) -> Data {
        values.withUnsafeBytes { Data($0) }
    }

    // Each bucket keeps its largest deviation from the chord between buckets.
    private static func reduce(_ samples: [Sample], limit: Int) -> [Sample] {
        guard samples.count>limit,let first = samples.first,let last = samples.last else { return samples }
        var result = [first]
        result.reserveCapacity(limit)
        for index in 0..<(limit-2) {
            let a = 1+index*(samples.count-2)/(limit-2)
            let b = 1+(index+1)*(samples.count-2)/(limit-2)
            let base = samples[a-1]
            let chord = samples[b]-base
            let length2 = max(1e-15,length_squared(chord))
            var best = samples[a]
            var score = -1.0
            for candidate in samples[a..<b] {
                let offset = candidate-base
                let fraction = min(1,max(0,dot(chord,offset)/length2))
                let distance = length_squared(offset-chord*fraction)
                if distance>score { best = candidate; score = distance }
            }
            result.append(best)
        }
        result.append(last)
        return result
    }

    static func build(_ samples: [Sample], inset: Bool, viewport:OrbitViewport? = nil,
                      boundedBreaks:Set<Int> = [], emptySceneExtent:[Sample] = []) -> RouteMesh {
        let valid = samples.filter { length_squared($0)<1e20 }
        // A cloud-only inset may frame known points but must never turn
        // those points into a route, an endpoint or a direction of travel.
        let extent = valid.isEmpty ? emptySceneExtent.filter { length_squared($0)<1e20 } : valid
        var low = extent.first ?? .zero
        var high = low
        for p in extent {
            low = simd_min(low,p)
            high = simd_max(high,p)
        }
        let center = (low+high)*0.5
        let radius = extent.reduce(1.2) { max($0,length($1-center)) }
        let scale = (inset ? 0.82 : 0.85)/radius
        func scene(_ p:Sample) -> Position {
            let v=(p-center)*scale
            return Position(Float(v.x),Float(v.z),Float(-v.y))
        }
        var points = [Position](), breaks=Set<Int>()
        let cap=inset ? 768 : 2304
        let routeFirst=valid.first.map(scene) ?? .zero, routeLast=valid.last.map(scene) ?? .zero
        if let view=viewport, valid.count>1,boundedBreaks.isEmpty {
            var pieces=[[Position]](), run=[Position]()
            var prior=scene(valid[0]), lastPixel=SIMD2<Float>(repeating:.infinity)
            func finish() {
                if run.count>1 { pieces.append(run) }
                run.removeAll(keepingCapacity:true); lastPixel=SIMD2(repeating:.infinity)
            }
            for p in valid.dropFirst() {
                let next=scene(p)
                if let (l,h)=view.clip(prior,next) {
                    let a=prior+(next-prior)*l, b=prior+(next-prior)*h
                    if run.isEmpty { run.append(a); lastPixel=view.pixel(view.local(a)) }
                    let screen=view.pixel(view.local(b))
                    // Retain the newest exact segment tip and only coalesce
                    // subpixel transitions. Do not join across offscreen gaps.
                    if length_squared(screen-lastPixel)>=2.25 || run.count==1 {
                        if length_squared(b-run[run.count-1])>1e-12 { run.append(b) }
                        lastPixel=screen
                    } else if run.count>1 { run[run.count-1]=b }
                    if h<1 { finish() }
                } else { finish() }
                prior=next
            }
            finish()
            let count=pieces.reduce(0){$0+$1.count}
            var rest=cap
            for piece in pieces where rest>=2 {
                let n=min(piece.count,rest,max(2,piece.count*cap/max(1,count)))
                if !points.isEmpty { breaks.insert(points.count) }
                for i in 0..<n { points.append(piece[i*(piece.count-1)/(n-1)]) }
                rest-=n
            }
        } else {
            // PiP supplies a validated, pre-bounded route and exact breaks.
            // Keep a duplicate endpoint on opposite sides of a real break.
            // Unknown gap indexes in a reordered/oversize external sequence
            // must not crash the app or create a false connecting mesh.
            let safe=boundedBreaks.isEmpty || (valid.count==samples.count && valid.count<=cap)
            for (i,p) in (safe ? reduce(valid,limit:cap) : []).enumerated() {
                let v=scene(p), gap=i>0 && boundedBreaks.contains(i)
                if !gap,let previous=points.last,length_squared(previous-v)<1e-10 { continue }
                if gap { breaks.insert(points.count) }
                points.append(v)
            }
        }
        let floor = Float((low.z-center.z)*scale)-(inset ? 0.11 : 0.075)
        let first = routeFirst
        let last = routeLast
        guard points.count>1 else {
            return RouteMesh(start:first,end:last,floor:floor,vertices:Data(),colors:Data(),
                             faces:Data(),guides:Data(),hasRoute:false,center:center,scale:scale)
        }
        let sides = inset ? 6 : 9
        let tube: Float = inset ? 0.016 : 0.011
        let rings = (0..<sides).map { i -> SIMD2<Float> in
            let angle = Float(i)*2*Float.pi/Float(sides)
            return SIMD2<Float>(cos(angle),sin(angle))
        }
        var vertices = [Position]()
        var colors = [SIMD4<Float>]()
        var indices = [UInt32]()
        var guides = [Position]()
        vertices.reserveCapacity(points.count*sides)
        colors.reserveCapacity(points.count*sides)
        indices.reserveCapacity((points.count-1)*sides*6)
        let range = Float(max(0.01,(high.z-low.z)*scale))
        let lowest = Float((low.z-center.z)*scale)
        let light = normalize(Position(0.25,0.94,0.44))
        var normal = Position(0,1,0)
        let baseColor = Position(0.43,0.61,0.73)
        let topColor = Position(0.90,0.95,0.98)
        for (i,p) in points.enumerated() {
            let previous = points[breaks.contains(i) ? i : max(0,i-1)]
            let next = points[breaks.contains(i+1) ? i : min(points.count-1,i+1)]
            let span = next-previous
            let fallback = length_squared(p-previous)>1e-12 ? p-previous : next-p
            let direction = length_squared(span)>1e-10 ? span : fallback
            let tangent = length_squared(direction)>1e-12 ? normalize(direction) : Position(1,0,0)
            let projected = normal-tangent*dot(tangent,normal)
            if length_squared(projected)>1e-5 {
                normal = normalize(projected)
            } else {
                let axis: Position = abs(tangent.y)<0.85 ? Position(0,1,0) : Position(1,0,0)
                normal = normalize(cross(axis,tangent))
            }
            let side = cross(tangent,normal)
            let height = min(1,max(0,(p.y-lowest)/range))
            let blend: Float = high.z-low.z<0.05 ? 0.33 : height
            let tint = baseColor+(topColor-baseColor)*blend
            for (j,r) in rings.enumerated() {
                let direction = normal*r.x+side*r.y
                let intensity = max(0,dot(light,direction))
                let shaded = tint*(0.65+0.35*intensity)+Position(repeating:0.34*pow(intensity,10))
                vertices.append(p+direction*tube)
                colors.append(SIMD4<Float>(shaded,1))
                if i>0 && !breaks.contains(i) {
                    let a = UInt32((i-1)*sides+j)
                    let b = UInt32((i-1)*sides+(j+1)%sides)
                    let c = a+UInt32(sides)
                    let d = b+UInt32(sides)
                    indices.append(a); indices.append(b); indices.append(c)
                    indices.append(c); indices.append(b); indices.append(d)
                }
            }
            let foot = Position(p.x,floor+0.002,p.z)
            if i>0 && !breaks.contains(i) {
                guides.append(Position(previous.x,floor+0.002,previous.z))
                guides.append(foot)
            }
            if i==0 || i==points.count-1 || (i%max(1,points.count/10)==0 && !inset) {
                guides.append(foot)
                guides.append(p)
            }
        }
        return RouteMesh(start:first,end:last,floor:floor,vertices:data(vertices),colors:data(colors),
                         faces:data(indices),guides:data(guides),hasRoute:true,center:center,scale:scale)
    }
}
