import Foundation
import simd

fileprivate typealias XY = SIMD2<Double>

private nonisolated func rotated(_ v: XY, _ yaw: Double) -> XY {
    let c = cos(yaw), s = sin(yaw)
    return XY(c*v.x-s*v.y,s*v.x+c*v.y)
}

private nonisolated func limited(_ v: XY, _ radius: Double) -> XY {
    v * min(1,radius/max(1e-12,length(v)))
}

// WGS-84 tangent plane at zero ellipsoidal height.
private nonisolated struct TangentPlane {
    private static let a = 6378137.0
    private static let e2 = 0.0066943799901413165
    private let origin: Vector
    private let east: Vector
    private let north: Vector
    private let up: Vector

    private static func ecef(_ lat: Double, _ lon: Double) -> Vector {
        let s = sin(lat), c = cos(lat)
        let n = a/sqrt(1-e2*s*s)
        return Vector(n*c*cos(lon),n*c*sin(lon),n*(1-e2)*s)
    }

    init(_ coordinate: XY) {
        let lat = coordinate.x * .pi/180, lon = coordinate.y * .pi/180
        origin = Self.ecef(lat,lon)
        east = Vector(-sin(lon),cos(lon),0)
        up = Vector(cos(lat)*cos(lon),cos(lat)*sin(lon),sin(lat))
        north = cross(up,east)
    }

    func project(_ coordinate: XY) -> XY? {
        let delta = Self.ecef(coordinate.x * .pi/180,coordinate.y * .pi/180)-origin
        guard length(delta)<250_000 else { return nil }
        return XY(dot(delta,east),dot(delta,north))
    }

    func coordinate(_ p: XY) -> (latitude: Double, longitude: Double)? {
        guard length(p)<250_000 else { return nil }
        let w = origin + east*p.x + north*p.y
        let metric = Vector(1,1,1/(1-Self.e2))
        let a = dot(up*metric,up), b = dot(w*metric,up), c = dot(w*metric,w)-Self.a*Self.a
        let discriminant = b*b-a*c
        guard discriminant>0, b>0 else { return nil }
        let xyz = w-up*(c/(b+sqrt(discriminant)))
        return (atan2(xyz.z*metric.z,hypot(xyz.x,xyz.y))*180 / .pi,atan2(xyz.y,xyz.x)*180 / .pi)
    }
}

nonisolated struct GeoReference: Codable, Sendable, Equatable {
    fileprivate let anchor: XY
    fileprivate var pivot: XY
    fileprivate var offset: XY
    fileprivate var yaw: Double
    var accuracy: Double
    var aligned: Bool
    var sessionYaw: Double { aligned ? -yaw : 0 }

    func coordinate(_ point: SIMD3<Double>) -> (latitude: Double, longitude: Double)? {
        let enu = offset + rotated(XY(point.x,point.y)-pivot,yaw)
        return TangentPlane(anchor).coordinate(enu)
    }

    func translated(by shift: SIMD3<Double>) -> GeoReference {
        rebased(shift:shift,angle:0)
    }

    func rebased(shift: Vector, angle: Double) -> GeoReference {
        var copy = self
        copy.pivot = rotated(pivot,angle)+XY(shift.x,shift.y)
        copy.yaw = atan2(sin(yaw-angle),cos(yaw-angle))
        return copy
    }
}

struct WorldBinding {
    private struct Pair {
        let local: XY
        let world: XY
        let sigma: Double
        let time: Double
        var weight: Double { 1/(sigma*sigma) }
    }

    private(set) var reference: GeoReference?
    private var anchor: XY?
    private var pairs = [Pair]()

    mutating func restore(_ reference: GeoReference?) {
        self.reference = reference
        anchor = reference?.anchor
        pairs.removeAll(keepingCapacity:true)
    }

    mutating func observe(_ fix: SatelliteFix, point: Vector, now: Double) {
        guard abs(now-fix.time)<=0.75, fix.accuracy>0, fix.accuracy<=10,
              abs(fix.latitude)<=90, abs(fix.longitude)<=180, length(point).isFinite else { return }
        if let previous = pairs.last {
            guard fix.time-previous.time>=0.75 else { return }
            if fix.time-previous.time>12 { restore(reference) }
        }
        let geo = XY(fix.latitude,fix.longitude)
        let p = XY(point.x,point.y)
        let base = anchor ?? geo
        guard let enu = TangentPlane(base).project(geo) else { return }
        let sigma = max(1,fix.accuracy)
        if let ref = reference {
            let local = p-ref.pivot, world = enu-ref.offset
            let error = ref.aligned ? length(world-rotated(local,ref.yaw)) : abs(length(world)-length(local))
            guard error<=max(5,2.5*hypot(sigma,ref.accuracy)) else { return }
        }
        if let last = pairs.last {
            let travel = length(p-last.local)
            let uncertainty = 2.5*hypot(sigma,last.sigma)
            let match = abs(length(enu-last.world)-travel)<=uncertainty+0.08*travel
            guard travel<=100*(fix.time-last.time), match else {
                if reference==nil && pairs.count==1 { restore(nil) }
                return
            }
        }
        anchor = base
        pairs.append(Pair(local:p,world:enu,sigma:sigma,time:fix.time))
        if pairs.count>96 { pairs.removeFirst() }
        guard pairs.count>=4 else { return }
        fit(base:base)
    }

    private mutating func fit(base: XY) {
        let weight = pairs.reduce(0.0) { $0+$1.weight }
        let center = pairs.reduce(XY.zero) { $0+$1.local*$1.weight } / weight
        let mean = pairs.reduce(XY.zero) { $0+$1.world*$1.weight } / weight
        let accuracy = sqrt(Double(pairs.count)/weight)
        var xx = 0.0, yy = 0.0, xy = 0.0, area = 0.0, radius = 0.0
        for pair in pairs {
            let x = pair.local-center, y = pair.world-mean
            xx += pair.weight*dot(x,x)
            yy += pair.weight*dot(y,y)
            xy += pair.weight*dot(x,y)
            area += pair.weight*(x.x*y.y-x.y*y.x)
            radius = max(radius,length(x))
        }
        let baseline = radius>=max(8,3*accuracy) && xx>weight*accuracy*accuracy
        let canRotate = baseline && yy>0.64*xx && yy<1.44*xx && hypot(xy,area)>0.93*sqrt(xx*yy)
        let angle = canRotate ? atan2(area,xy) : (reference?.yaw ?? 0)
        var squared = 0.0
        for pair in pairs {
            let residual = length(pair.world-mean-rotated(pair.local-center,angle))
            guard residual<=2.5*pair.sigma else { return }
            squared += pair.weight*residual*residual
        }
        let sigma = hypot(accuracy,sqrt(squared/weight))
        guard var ref = reference else {
            guard canRotate || radius<=1 else { return }
            reference = GeoReference(anchor:base,pivot:center,offset:mean,yaw:angle,accuracy:sigma,aligned:canRotate)
            return
        }
        if !ref.aligned && !canRotate && radius>1 { return }
        let difference = atan2(sin(angle-ref.yaw),cos(angle-ref.yaw))
        let bound = min(0.2,1/max(1,length(center-ref.pivot)+radius))
        ref.yaw += max(-bound,min(bound,difference*(ref.aligned ? 0.2 : 1)))
        let target = mean+rotated(ref.pivot-center,angle)
        ref.offset += limited((target-ref.offset)*0.2,0.5)
        ref.aligned = ref.aligned || (canRotate && abs(difference)<=bound+0.01)
        ref.accuracy = sigma
        reference = ref
    }
}
