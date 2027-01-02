#if DEBUG && targetEnvironment(simulator)
import Foundation

// Synthetic archive input ONLY. These fixtures do not grant permission, create
// Core Location updates, or report a successful field walk.
nonisolated enum TripMapUITestFixture {
    static func points(_ mode:String) -> [TrackingPoint] {
        var values=[TrackingPoint]()
        values.reserveCapacity(12)
        let system=mode != "--map-fixture-fused" && mode != "--map-fixture-empty"
        let fused=mode != "--map-fixture-system" && mode != "--map-fixture-empty"
        for i in 0..<12 {
            let x:Double=31.22+Double(i)*0.0001
            let y:Double=121.47+Double(i)*0.0001
            let time:Double=1_730_000_000+Double(i)
            let coordinate:SIMD2<Double>? = fused ? SIMD2<Double>(x+0.0002,y) : nil
            let stamp=TrackingMapStamp(fixTime:system ? time-0.25 : nil,systemUsable:system,
                fused:coordinate,fitAccuracy:fused ? 4 : nil,aligned:true)
            let point=TrackingPoint(id:i,timestamp:time,source:.imuFallback,x:Double(i),y:Double(i),z:0,
                speed:1,heading:0,stepDisplacement:1,headingChange:0,distanceFromStart:Double(i),
                bearingFromStart:0,cumulativeError:1,instantaneousError:nil,residual:0,accResidual:nil,
                isZUPTActive:false,slamConfidence:"-",coordinateBreak:i==6 ? true : nil,
                latitude:system ? x : nil,longitude:system ? y : nil,gnssAccuracy:system ? 2 : nil,
                mapStamp:stamp,
                gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
            values.append(point)
        }
        return values
    }
}
#endif
