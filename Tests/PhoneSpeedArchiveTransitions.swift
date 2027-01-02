import Foundation

/// Integration with the real SessionWriter JSON transaction and on-disk decoder.
/// No ordinary distance threshold is crossed by this stationary sensor fixture.
@main struct PhoneSpeedArchiveTransitions {
    static func main() async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let meta=SessionMetadata(startTime:Date(),recordingMode:"Space",timeInterval:0,spaceInterval:10,
            initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
        let writer=SessionWriter(meta,format:.json,id:UUID(),directory:directory)
        writer.onError={ fatalError($0) }
        var display=PhoneSpeedDisplay(), last:TrackingPoint?
        for id in 0...32 {
            let t=Double(id)/4
            if id==1 { display.observeLocation(speed:7,accuracy:0.16,time:t,now:t) }
            if id==16 { display.observeLocation(speed:1.2,accuracy:0.16,time:t,now:t) }
            if id==12 || id==20 { display.observeLocation(speed:0.10,accuracy:0.16,time:t,now:t) }
            let r=display.reading(at:t)
            guard PhoneSpeedArchiveGate.shouldSave(regular:last==nil,reading:r,lastAvailable:last?.groundSpeedAvailable,
                lastSpeed:last?.speed,lastSource:last?.groundSpeedSource) else { continue }
            var p=TrackingPoint(id:id,timestamp:t,source:.imuFallback,x:0,y:0,z:0,speed:r.speed ?? 0,heading:0,
                stepDisplacement:0,headingChange:0,distanceFromStart:0,bearingFromStart:0,cumulativeError:0,
                instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",
                latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,
                acceleration:nil,rotationRate:nil,bleDevices:nil)
            p.groundSpeedAvailable=r.speed != nil; p.groundSpeedSource=r.source.rawValue
            writer.append(p,distance:0); last=p
        }
        await withCheckedContinuation { c in writer.flush(0,finish:true) { c.resume() } }
        let session=try JSONDecoder().decode(TrackingSession.self,from:Data(contentsOf:writer.url))
        precondition(session.points.map(\.id)==[0,1,9,12,16,20,28])
        precondition(session.points.map(\.recordedSpeed)==[nil,7,nil,0,1.2,0,nil])
        precondition(session.points[3].groundSpeedSource==PhoneSpeedDisplay.Source.stationary.rawValue)
        precondition(session.points.last?.groundSpeedAvailable==false && session.totalDistance==0)
        print("PASS actual distance-mode JSON write/reopen: 33 sensor ticks, no distance change, exactly 7 evidence edges [unknown, 7, unknown, confirmed 0, 1.2, confirmed 0, unknown]; last value not held.")
    }
}
