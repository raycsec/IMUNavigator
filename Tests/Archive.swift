import Foundation
import SQLite3

@main struct Archive {
    static func main() async throws {
        try FileManager.default.createDirectory(at:URL.documentsDirectory,withIntermediateDirectories:true)
        let meta = SessionMetadata(startTime:Date(),recordingMode:"Time",timeInterval:0,spaceInterval:0,initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
        for format in [StorageFormat.json,.sqlite] {
            let writer = SessionWriter(meta,format:format)
            writer.onError = { fatalError($0) }
            for i in 1...600 {
                let point = TrackingPoint(id:i,timestamp:Double(i)/100,source:.imuFallback,x:Double(i),y:0,z:0,speed:0,heading:0,stepDisplacement:0,headingChange:0,distanceFromStart:0,bearingFromStart:0,cumulativeError:0,instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
                writer.append(point,distance:Double(i))
            }
            await withCheckedContinuation { c in writer.flush(600,finish:true) { c.resume() } }
            let session: TrackingSession?
            if format == .json {
                session = try JSONDecoder().decode(TrackingSession.self,from:Data(contentsOf:writer.url))
            } else {
                var db: OpaquePointer?
                precondition(sqlite3_open(writer.url.path,&db) == SQLITE_OK)
                session = SessionWriter.read(db)
                sqlite3_close(db)
            }
            precondition(session?.points.count == 600 && session?.totalDistance == 600 && session?.points.last?.id == 600)
            print(format,try Data(contentsOf:writer.url).count)
            try FileManager.default.removeItem(at:writer.url)
        }
    }
}
