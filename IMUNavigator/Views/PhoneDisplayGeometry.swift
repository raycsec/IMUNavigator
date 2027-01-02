import Foundation

/// Viewport-homogeneous point (u*z, v*z, z); u/v are in normalized view coordinates.
/// Clip the segment before the perspective divide, including when neither endpoint is in view.
struct PhoneViewport: Sendable {
    typealias H = SIMD3<Double>
    typealias UV = SIMD2<Double>
    struct Edge: Sendable {
        let a: H
        let b: H
        var start: UV { UV(a.x,a.y)/a.z }
        var end: UV { UV(b.x,b.y)/b.z }
        func depth(at t: Double) -> Double { 1/((1-t)/a.z+t/b.z) }
    }
    static let near = 0.15
    static let far = 160.0

    static func clip(_ a:H,_ b:H) -> Edge? {
        guard a.x.isFinite,a.y.isFinite,a.z.isFinite,b.x.isFinite,b.y.isFinite,b.z.isFinite else { return nil }
        var first = 0.0, last = 1.0
        func plane(_ x:Double,_ y:Double) -> Bool {
            if x < 0 {
                guard y >= 0 else { return false }
                first = max(first,x/(x-y))
            } else if y < 0 { last = min(last,x/(x-y)) }
            return first <= last
        }
        guard plane(a.z-near,b.z-near),plane(far-a.z,far-b.z),plane(a.x,b.x),plane(a.z-a.x,b.z-b.x),
              plane(a.y,b.y),plane(a.z-a.y,b.z-b.y) else { return nil }
        let d = b-a
        return Edge(a:a+d*first,b:a+d*last)
    }
}

/// Display paired displacement, not the global coordinates nor histories from different time spans.
struct PhoneAlignmentComparison: Sendable {
    typealias V = SIMD3<Double>
    typealias P = SIMD2<Double>
    typealias Sample = (TimeInterval,V)
    let visual: [P]
    let inertial: [P]
    let duration: Double
    let visualTravel: Double
    let inertialTravel: Double

    init?(_ lhs:[Sample],_ rhs:[Sample],yaw: Double,mirrorX: Bool,mirrorY: Bool) {
        guard let la = lhs.first?.0,let lb = lhs.last?.0,let ra = rhs.first?.0,let rb = rhs.last?.0 else { return nil }
        let from = max(la,ra), to = min(lb,rb)
        guard from.isFinite,to.isFinite,yaw.isFinite,to-from >= 0.20 else { return nil }
        func crop(_ series:[Sample]) -> [P]? {
            var out = [P]()
            guard series.count > 1 else { return nil }
            for i in 1..<series.count {
                let (a,v) = series[i-1],(b,w) = series[i]
                guard a.isFinite,b.isFinite,b>a else { return nil }
                guard b>=from, a<=to else { continue }
                guard b-a<=0.75,v.x.isFinite,v.y.isFinite,w.x.isFinite,w.y.isFinite else { return nil }
                let p = P(v.x,v.y),q = P(w.x,w.y)
                if out.isEmpty { out.append(p+(q-p)*((max(a,from)-a)/(b-a))) }
                out.append(p+(q-p)*((min(b,to)-a)/(b-a)))
                if b>=to { break }
            }
            guard let origin = out.first,out.count > 1 else { return nil }
            return out.map { $0-origin }
        }
        guard let l = crop(lhs),let r = crop(rhs) else { return nil }
        let c = cos(yaw),s = sin(yaw)
        visual = l
        inertial = r.map { p in
            let x = c*p.x-s*p.y,y = s*p.x+c*p.y
            return P(mirrorX ? -x : x,mirrorY ? -y : y)
        }
        func travel(_ path:[P]) -> Double {
            zip(path,path.dropFirst()).reduce(0) { sum,edge in
                sum+hypot(edge.1.x-edge.0.x,edge.1.y-edge.0.y)
            }
        }
        visualTravel = travel(l)
        inertialTravel = travel(r)
        duration = to-from
    }
}
