import Foundation

/// An integral of velocity standard deviation over the accepted motion intervals
/// of this trip, expressed in meters. Not a measured position error or a speed.
struct TripPositionUncertainty {
    private(set) var cumulative = 0.0
    private(set) var lastSecond: Double?
    private var intervalStart: Double?
    private var intervalBase = 0.0
    private var previous: Double?

    mutating func observe(time: Double, elapsed: Double, variance: Double, stopped: Bool) {
        guard time.isFinite, elapsed.isFinite, elapsed > 0, elapsed <= 0.2,
              variance.isFinite, variance >= 0,
              previous.map({ time > $0 }) ?? true else { return }
        if intervalStart == nil || previous.map({ time - $0 > 0.2 }) == true {
            // Don't splice data across a suspension into a purported one-second window.
            intervalStart = time - elapsed
            intervalBase = cumulative
            lastSecond = nil
        }
        if !stopped { cumulative += sqrt(variance) * elapsed }
        previous = time
        if let start = intervalStart, time - start >= 1 {
            lastSecond = cumulative - intervalBase
            intervalStart = time
            intervalBase = cumulative
        }
    }
}
