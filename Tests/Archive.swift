import Foundation
import SQLite3

@main struct Archive {
    static func main() async throws {
        try FileManager.default.createDirectory(at:URL.documentsDirectory,withIntermediateDirectories:true)
        let meta = SessionMetadata(startTime:Date(),recordingMode:"Time",timeInterval:0,spaceInterval:0,initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
        for format in [StorageFormat.json,.sqlite] {
            let epoch = UUID()
            let writer = SessionWriter(meta,format:format,id:epoch)
            precondition(writer.url.deletingPathExtension().lastPathComponent.hasSuffix(epoch.uuidString))
            writer.onError = { fatalError($0) }
            writer.prefixPath = [Vector(5,0,0)]
            writer.rebase = RouteRebase(lastID:3,shift:Vector(2,3,0))
            var binding = WorldBinding()
            for i in 1...6 {
                let fix = SatelliteFix(time:Double(i),latitude:30,longitude:120,accuracy:3)
                binding.observe(fix,point:.zero,now:Double(i))
            }
            writer.geoReference = binding.reference
            precondition(writer.geoReference != nil)
            for i in 1...600 {
                let point = TrackingPoint(id:i,timestamp:Double(i)/100,source:.imuFallback,x:Double(i),y:0,z:0,speed:0,heading:0,stepDisplacement:0,headingChange:0,distanceFromStart:0,bearingFromStart:0,cumulativeError:0,instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
                writer.append(point,distance:Double(i))
            }
            await withCheckedContinuation { c in writer.flush(600,finish:true) { c.resume() } }
            precondition(SessionWriter.archiveID(at:writer.url)==epoch)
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
            guard let session else { fatalError("missing session") }
            precondition(session.id == epoch)
            precondition(session.geoReference == binding.reference && session.prefixPath == [Vector(5,0,0)])
            precondition(session.preview(session.points[0]).x==3 && session.preview(session.points[3]).x==4)
            print(format,try Data(contentsOf:writer.url).count)
            let renamed = URL.documentsDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(writer.url.pathExtension)
            try FileManager.default.moveItem(at:writer.url,to:renamed)
            precondition(SessionWriter.archiveID(at:renamed)==epoch)
            try FileManager.default.removeItem(at:renamed)
        }
        let fallback = SessionWriter(meta,format:.json)
        defer { try? FileManager.default.removeItem(at:fallback.url) }
        let nested = UUID().uuidString
        let large = String(repeating:"x",count:90_000)
        let wrong = #"{"metadata":{"id":"\#(nested)","value":"\",}"}, "points":["\#(large)"]}"#
        try Data(wrong.utf8).write(to:fallback.url)
        precondition(SessionWriter.archiveID(at:fallback.url)==nil)
        let id = UUID()
        let good = #"{"metadata":{"id":"\#(nested)","value":"\",}"}, "id" : "\#(id.uuidString)", "points":["\#(large)"]}"#
        try Data(good.utf8).write(to:fallback.url)
        precondition(SessionWriter.archiveID(at:fallback.url)==id)
        let missing = fallback.url.deletingPathExtension().appendingPathExtension("sqlite")
        precondition(SessionWriter.archiveID(at:missing)==nil && !FileManager.default.fileExists(atPath:missing.path))
        try verifyLegacyAndLimit(missing,id:id)
        print("PASS archive identity across JSON, SQLite, rename and bounded header lookup")
    }

    static func verifyLegacyAndLimit(_ url: URL, id: UUID) throws {
        var db: OpaquePointer?
        var stmt: OpaquePointer?
        defer {
            sqlite3_finalize(stmt)
            sqlite3_close(db)
            try? FileManager.default.removeItem(at:url)
        }
        precondition(sqlite3_open(url.path,&db)==SQLITE_OK)
        precondition(sqlite3_exec(db,"CREATE TABLE session(metadata TEXT, points BLOB, distance REAL)",nil,nil,nil)==SQLITE_OK)
        precondition(SessionWriter.archiveID(at:url)==nil)
        precondition(sqlite3_exec(db,"CREATE TABLE chunks(payload BLOB NOT NULL)",nil,nil,nil)==SQLITE_OK)
        var raw = Data(#"{"id":"\#(id.uuidString)","padding":""#.utf8)
        raw.append(Data(repeating:120,count:8*1024*1024))
        raw.append(contentsOf:[34,125])
        let compressed = try (raw as NSData).compressed(using:.lzfse)
        precondition(sqlite3_prepare_v2(db,"INSERT INTO chunks VALUES (?)",-1,&stmt,nil)==SQLITE_OK)
        precondition(sqlite3_bind_blob(stmt,1,compressed.bytes,Int32(compressed.length),unsafeBitCast(-1,to:sqlite3_destructor_type.self))==SQLITE_OK)
        precondition(sqlite3_step(stmt)==SQLITE_DONE)
        precondition(SessionWriter.archiveID(at:url)==nil)
    }
}
