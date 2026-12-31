import Foundation

/// Display-only: projects the archived personal route into a fixed isometric
/// overview. Order is preserved; the clip is a time-compressed illustration,
/// not a reconstruction of the person's original speed or any geographic map.
struct TripReplayPlan: Sendable {
    struct Sample: Sendable {
        let p: SIMD3<Double>
        let breakBefore: Bool
    }
    struct Pixel: Equatable, Sendable {
        let xy: SIMD2<Double>
        let breakBefore: Bool
    }
    static let width = 640, height = 360, fps = 15
    let path: [Pixel]
    let frames: Int
    var seconds: Double { Double(frames)/Double(Self.fps) }

    init?(_ samples:[Sample]) {
        guard samples.count >= 2 else { return nil }
        // Bounded export. Input is the archive's display preview, not a new scan.
        let step = max(1,(samples.count+799)/800)
        var flat = [(SIMD2<Double>,Bool)](), pendingGap = true
        for (i,s) in samples.enumerated() {
            if s.breakBefore { pendingGap = true }
            let p = s.p
            guard p.x.isFinite,p.y.isFinite,p.z.isFinite,
                  max(abs(p.x),max(abs(p.y),abs(p.z))) < 1e8 else { pendingGap = true; continue }
            guard i%step == 0 || i == samples.count-1 else { continue }
            flat.append((SIMD2((p.x-p.y)*0.7071,(p.x+p.y)*0.34+p.z*0.87),pendingGap))
            pendingGap = false
        }
        guard let first = flat.first,flat.count>1 else { return nil }
        var low = first.0, high = low,hasSegment = false
        for i in flat.indices {
            let v = flat[i].0
            low = SIMD2(min(low.x,v.x),min(low.y,v.y))
            high = SIMD2(max(high.x,v.x),max(high.y,v.y))
            if i>0 && !flat[i].1 && hypot(v.x-flat[i-1].0.x,v.y-flat[i-1].0.y)>0.01 { hasSegment = true }
        }
        guard hasSegment else { return nil }
        let scale = min(584/max(1,high.x-low.x),286/max(1,high.y-low.y))
        let center = (high+low)/2
        path = flat.map { Pixel(xy:($0.0-center)*scale+SIMD2(320,176),breakBefore:$0.1) }
        frames = min(270,max(90,flat.count/3)) // 6–18 s; finite, one pass, never loop.
    }
    func lastIndex(frame:Int)->Int {
        min(path.count-1,max(0,frame)*(path.count-1)/(frames-1))
    }
}


// Only resume a finite player after PiP exit if AVKit actually restored the
// app's visible foreground player. Closing the floating player is not a grant
// for any residual background playback or sensor activity.
enum TripReplayExit {
    static func keepPlayer(restored:Bool,foreground:Bool,attached:Bool) -> Bool {
        restored && foreground && attached
    }
}
