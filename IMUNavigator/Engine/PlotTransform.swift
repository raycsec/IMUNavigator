import Foundation

nonisolated struct PlotTransform {
    typealias XY = SIMD2<Double>
    var center: XY
    var angle: Double
    var scale: Double
    var pan = XY.zero

    static func rotate(_ p: XY, _ angle: Double) -> XY {
        let c = cos(angle), s = sin(angle)
        return XY(c*p.x-s*p.y, s*p.x+c*p.y)
    }

    static func fit(_ points: [XY], size: XY, angle: Double) -> Self {
        var low = XY(repeating:Double.infinity)
        var high = -low
        let c = cos(angle), s = sin(angle)
        for p in points {
            let x = p.x*c+p.y*s, y = p.x*s-p.y*c
            low.x = min(low.x,x)
            low.y = min(low.y,y)
            high.x = max(high.x,x)
            high.y = max(high.y,y)
        }
        if points.isEmpty { low = .zero; high = .zero }
        let span = high-low
        let scale = min(max(1,size.x-54)/max(1,span.x),max(1,size.y-52)/max(1,span.y))
        let pivot = rotate((low+high)*0.5,-angle)
        return Self(center:XY(pivot.x,-pivot.y),angle:angle,scale:scale)
    }

    func project(_ p: XY, size: XY) -> XY {
        let delta = p-center
        return size*0.5+pan+Self.rotate(XY(delta.x,-delta.y),angle)*scale
    }

    func unproject(_ p: XY, size: XY) -> XY {
        let delta = Self.rotate((p-size*0.5-pan)/scale,-angle)
        return center+XY(delta.x,-delta.y)
    }

    var ruler: Double {
        let target = 72/scale
        let factor = pow(10,floor(log10(target)))
        let ratio = target/factor
        return factor * (ratio>=5 ? 5 : ratio>=2 ? 2 : 1)
    }
}
