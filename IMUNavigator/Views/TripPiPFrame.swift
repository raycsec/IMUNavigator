import Foundation

/// Only render values the app has already published for display. No sensor,
/// timer, file, network, or audio access. All coordinates are session-local.
nonisolated struct TripPiPFrame: Equatable, Sendable {
    struct Point: Equatable, Sendable { let p:SIMD3<Double>; let gap:Bool }
    let path:[Point]
    let cloud:[SIMD3<Double>]
    let caption:String
    let clock:String
    var cloudWeights:[Float] = []
    var canvasWidth:Int = TripPiPPixels.initialWidth
    var fusionReadout:String = ""
    var hasContent:Bool { !path.isEmpty || !cloud.isEmpty }

    /// Includes both endpoints, bounds work without copying an entire high-density cloud.
    static func sampledIndices(_ count:Int, limit:Int) -> [Int] {
        guard count>0,limit>0 else { return [] }
        let n = min(count,limit)
        if n==1 { return [count-1] }
        return (0..<n).map { $0*(count-1)/(n-1) }
    }
    static func finite(_ p:SIMD3<Double>)->Bool {
        p.x.isFinite && p.y.isFinite && p.z.isFinite && max(abs(p.x),max(abs(p.y),abs(p.z))) < 100_000_000
    }
}

/// AVKit supplies pixels (not points). Quantize upward to avoid repeated
/// reallocations while pinching, with a bounded 1080p maximum. Before the
/// first size callback stage a 720p overview instead of a 320px thumbnail.
nonisolated enum TripPiPPixels {
    static let initialWidth = 1280
    static let maximumWidth = 1920
    static func width(for requested:Int) -> Int {
        switch requested {
        case ...640: 640
        case ...960: 960
        case ...1280: 1280
        case ...1600: 1600
        default: maximumWidth
        }
    }
    static func height(_ w:Int)->Int { w*9/16 }
    static func viewport(_ w:Int)->(width:Int,height:Int) { (w*476/640,w*280/640) }
    static func routeBudget(_ w:Int)->Int { min(640,w*3/4) }
    static func cloudBudget(_ w:Int)->Int { min(1600,w*w*1200/(640*640)) }
}
