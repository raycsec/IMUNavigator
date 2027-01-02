import Foundation

/// Native production archive builder (same JSON fields and fitted-coordinate
/// lane used by the UI). No GPS service, private route or time-setting change.
@main enum TripMapArchiveClockCheck {
    typealias P=SIMD2<Double>
    static func make(_ n:Int,_ time:Double,_ epoch:UInt64?) -> TrackingPoint {
        let x=Double(n), y=1.0
        return TrackingPoint(id:n,timestamp:time,source:.imuFallback,x:x,y:y,z:0,speed:1,heading:0,
            stepDisplacement:1,headingChange:0,distanceFromStart:x,bearingFromStart:0,cumulativeError:1,
            instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",
            latitude:x,longitude:y,gnssAccuracy:2,mapStamp:.init(fixTime:time-0.125,systemUsable:true,
                fused:P(x,y+0.1),fitAccuracy:2,aligned:true,clockEpoch:epoch),gnssAltitude:nil,
            barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
    }
    static func main() throws {
        var archive=TripMapArchive()
        let points=[make(1,999,nil),make(2,1000,0),make(9,990,0),make(3,201,1),
                    make(9,1001,0),make(4,202,1)]
        let saved=try JSONDecoder().decode([TrackingPoint].self,from:JSONEncoder().encode(points))
        for p in saved { archive.observeSaved(p) }
        var map=archive.snapshot()
        precondition(map.system.runs==[[P(1,1),P(2,1)],[P(3,1),P(4,1)]])
        precondition(map.fused.runs==[[P(1,1.1),P(2,1.1)],[P(3,1.1),P(4,1.1)]])
        precondition(map.system.tip?.time==201.875 && map.fused.tip?.time==202)
        archive.beginClockEpoch()
        precondition(archive.clockEpoch==2)
        map=archive.snapshot()
        precondition(map.system.interrupted && map.fused.interrupted)
        archive.observeSaved(make(9,203,1))
        map=archive.snapshot(); precondition(map.system.tip?.time==201.875 && map.fused.tip?.time==202)
        archive.observeSaved(make(5,22,2))
        map=archive.snapshot()
        precondition(map.system.runs.last==[P(5,1)] && map.fused.runs.last==[P(5,1.1)])
        print("PASS actual map archive JSON: pre-epoch compatibility, two genuine rollbacks, delayed old record rejected, both lanes stay segmented")
    }
}
