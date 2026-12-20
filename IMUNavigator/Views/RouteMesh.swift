import Foundation
import simd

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

    static func build(_ samples: [Sample], inset: Bool) -> RouteMesh {
        let valid = samples.filter { length_squared($0)<1e20 }
        var low = valid.first ?? .zero
        var high = low
        for p in valid {
            low = simd_min(low,p)
            high = simd_max(high,p)
        }
        let center = (low+high)*0.5
        let radius = valid.reduce(1.2) { max($0,length($1-center)) }
        let scale = (inset ? 0.82 : 0.85)/radius
        var points = [Position]()
        for p in reduce(valid,limit:inset ? 768 : 2304) {
            let raw = (p-center)*scale
            let v = Position(Float(raw.x),Float(raw.z),Float(-raw.y))
            if let previous = points.last, length_squared(previous-v)<1e-10 { continue }
            points.append(v)
        }
        let floor = Float((low.z-center.z)*scale)-(inset ? 0.11 : 0.075)
        let first = points.first ?? .zero
        let last = points.last ?? .zero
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
        let cyan = Position(0.72,0.86,0.95)
        let blue = Position(0.34,0.57,0.88)
        let violet = Position(0.97,0.73,0.50)
        for (i,p) in points.enumerated() {
            let previous = points[max(0,i-1)]
            let next = points[min(points.count-1,i+1)]
            let span = next-previous
            let fallback = i>0 ? p-previous : next-p
            let tangent = normalize(length_squared(span)>1e-10 ? span : fallback)
            let projected = normal-tangent*dot(tangent,normal)
            if length_squared(projected)>1e-5 {
                normal = normalize(projected)
            } else {
                let axis: Position = abs(tangent.y)<0.85 ? Position(0,1,0) : Position(1,0,0)
                normal = normalize(cross(axis,tangent))
            }
            let side = cross(tangent,normal)
            let height = min(1,max(0,(p.y-lowest)/range))
            let progress = Float(i)/Float(points.count-1)
            let blend = min(1,height*0.8+progress*0.2)
            let tint: Position
            if blend<0.5 { tint = blue+(cyan-blue)*(blend*2) }
            else { tint = cyan+(violet-cyan)*(blend*2-1) }
            for (j,r) in rings.enumerated() {
                let direction = normal*r.x+side*r.y
                let intensity = max(0,dot(light,direction))
                let shaded = tint*(0.65+0.35*intensity)+Position(repeating:0.34*pow(intensity,10))
                vertices.append(p+direction*tube)
                colors.append(SIMD4<Float>(shaded,1))
                if i>0 {
                    let a = UInt32((i-1)*sides+j)
                    let b = UInt32((i-1)*sides+(j+1)%sides)
                    let c = a+UInt32(sides)
                    let d = b+UInt32(sides)
                    indices.append(a); indices.append(b); indices.append(c)
                    indices.append(c); indices.append(b); indices.append(d)
                }
            }
            let foot = Position(p.x,floor+0.002,p.z)
            if i>0 {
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
