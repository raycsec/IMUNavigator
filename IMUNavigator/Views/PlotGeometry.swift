import CoreGraphics
import Foundation

nonisolated struct PlotGeometry: @unchecked Sendable {
    typealias XY = PlotTransform.XY
    struct Sample: Sendable {
        let point: SIMD3<Double>
        let gap: Bool

        init(_ point:SIMD3<Double>,gap:Bool = false) {
            self.point = point
            self.gap = gap
        }
    }
    struct Layer {
        let index: Int
        let path: CGPath
    }

    let fit: PlotTransform
    let scale: Double
    let low: Double
    let high: Double
    let start: XY?
    let end: XY?
    let history: CGPath?
    let layers: [Layer]
    private let targets: [XY]

    init(route:[Sample],past:[SIMD3<Double>],size:XY,angle:Double,
         manualScale:Double?,low:Double,high:Double) {
        let targetXY = route.map { XY($0.point.x,$0.point.y) }
        let historyXY = past.map { XY($0.x,$0.y) }
        let combined = (historyXY+targetXY).filter { $0.x.isFinite && $0.y.isFinite }
        let auto = PlotTransform.fit(combined,size:size,angle:angle)
        let factor = min(12000,max(0.00001,manualScale ?? auto.scale))
        var lo = low, hi = high
        for point in past where point.z.isFinite {
            lo = min(lo,point.z)
            hi = max(hi,point.z)
        }
        targets = targetXY
        start = combined.count > 1 ? combined.first : nil
        end = combined.last
        fit = auto
        scale = factor
        self.low = lo
        self.high = hi

        func projected(_ point:XY) -> CGPoint {
            let d = (point-auto.center)*factor
            return CGPoint(x:d.x,y:-d.y)
        }
        func near(_ a:CGPoint,_ b:CGPoint) -> Bool {
            let x = a.x-b.x, y = a.y-b.y
            return x*x+y*y < 0.75*0.75
        }
        let old = CGMutablePath()
        var anchor: CGPoint?
        for (i,xy) in historyXY.enumerated() {
            let p = projected(xy)
            guard p.x.isFinite,p.y.isFinite else { anchor = nil; continue }
            if let anchor {
                if near(p,anchor) && i+1 < historyXY.count { continue }
                old.addLine(to:p)
            } else { old.move(to:p) }
            anchor = p
        }
        history = old.isEmpty ? nil : old.copy()

        let paths = (0..<24).map { _ in CGMutablePath() }
        anchor = nil
        var lastBucket = -1
        for (i,xy) in targetXY.enumerated() {
            let p = projected(xy)
            guard p.x.isFinite,p.y.isFinite else { anchor = nil; continue }
            if let from = anchor,!route[i].gap {
                if near(from,p) && i+1 < route.count && !route[i+1].gap { continue }
                let z = route[i].point.z
                let fraction = hi-lo < 0.05 || !z.isFinite ? 0.33 : min(1,max(0,(z-lo)/(hi-lo)))
                let bucket = Int(fraction*23)
                if lastBucket != bucket { paths[bucket].move(to:from) }
                paths[bucket].addLine(to:p)
                lastBucket = bucket
            } else { lastBucket = -1 }
            anchor = p
        }
        layers = paths.enumerated().compactMap { index,path in
            guard !path.isEmpty,let immutable = path.copy() else { return nil }
            return Layer(index:index,path:immutable)
        }
    }

    func nearest(_ target:XY) -> Int? {
        var minimum = Double.infinity
        var winner: Int?
        for (i,p) in targets.enumerated() {
            let delta = p-target
            let d = delta.x*delta.x+delta.y*delta.y
            if d < minimum { minimum = d; winner = i }
        }
        return winner
    }
}
