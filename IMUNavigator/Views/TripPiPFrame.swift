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
    var canvasWidth:Int = 640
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
