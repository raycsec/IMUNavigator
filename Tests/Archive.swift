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
                var point = TrackingPoint(id:i,timestamp:Double(i)/100,source:.imuFallback,x:Double(i),y:0,z:0,speed:0,heading:0,stepDisplacement:0,headingChange:0,distanceFromStart:0,bearingFromStart:0,cumulativeError:0,instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
                if i==2 { point.vehicleCourseAvailable=false; point.groundSpeedAvailable=false; point.groundSpeedSource="waiting" }
                if i==3 { point.groundSpeedAvailable=true; point.groundSpeedSource="stopped" }
                if i==12 {
                    point.coordinateBreak=true
                    point.mapStamp = TrackingMapStamp(fixTime:123,systemUsable:true,fused:SIMD2(31.22,121.47),fitAccuracy:2,aligned:true,clockEpoch:3)
                }
                if i==13 { point.mapStamp = TrackingMapStamp() }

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
                var pages=[SessionWriter.SamplePage]()
                session = SessionWriter.read(db,onPage:{ pages.append($0) })
                sqlite3_close(db)
                let source=SessionWriter.samples(in:writer.url,pages:pages,id:epoch,rebase:session?.rebase)
                precondition(source.count==600 && source.sample(599)?.id==600 && source.sample(600)==nil)
                precondition(source.sample(0)?.point.x==3 && source.sample(3)?.point.x==4)
                precondition(source.sample(11)?.gapBefore==true && source.sample(10)?.gapBefore==false)
                var seen=[Int]()
                precondition(source.visit(251..<260,{ _,p in seen.append(p.id) }))
                precondition(seen==Array(252...260))
            }
            precondition(session?.points.count == 600 && session?.totalDistance == 600 && session?.points.last?.id == 600)
            guard let session else { fatalError("missing session") }
            precondition(session.id == epoch)
            precondition(session.points[1].displayedHeading == nil && session.points[0].displayedHeading == 0)
            // Both JSON and SQLite/LZFSE: legacy zero is still an archived number;
            // an explicit unavailable measurement never becomes a reported stop.
            precondition(session.points[0].groundSpeedAvailable == nil && session.points[0].recordedSpeed == 0)
            precondition(session.points[1].recordedSpeed == nil && session.points[1].groundSpeedSource == "waiting")
            precondition(session.points[2].groundSpeedAvailable == true && session.points[2].recordedSpeed == 0)
            precondition(session.points[11].mapStamp?.fixTime==123 && session.points[11].mapStamp?.fused==SIMD2(31.22,121.47))
            precondition(session.points[11].mapStamp?.clockEpoch==3)
            precondition(session.points[12].mapStamp != nil && session.points[12].mapStamp?.fused==nil)
            precondition(session.points[13].mapStamp==nil) // legacy missing field

            precondition(session.points[11].startsNewSegment && session.points[11].gapSeconds==nil && !session.points[10].startsNewSegment)
            precondition(session.geoReference == binding.reference && session.prefixPath == [Vector(5,0,0)])
            precondition(session.preview(session.points[0]).x==3 && session.preview(session.points[3]).x==4)
            print(format,try Data(contentsOf:writer.url).count)
            let renamed = URL.documentsDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(writer.url.pathExtension)
            try FileManager.default.moveItem(at:writer.url,to:renamed)
            precondition(SessionWriter.archiveID(at:renamed)==epoch)
            try FileManager.default.removeItem(at:renamed)
        }
        try await verifySQLiteFailureRecovery(meta)
        try await verifyUnplottedSample(meta)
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

    /// On Apple this uses the actual LZFSE encoder/decoder and SQLite lock manager.
    static func verifySQLiteFailureRecovery(_ meta:SessionMetadata) async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let id=UUID()
        var holder:SessionWriter?=SessionWriter(meta,format:.sqlite,id:id,directory:directory)
        let url=holder!.url
        final class Flag: @unchecked Sendable {
            let lock=NSLock(); var errors=0
            func note(){ lock.withLock { errors+=1 } }
            var count:Int { lock.withLock { errors } }
        }
        let flag=Flag()
        holder!.onError={_ in flag.note()}
        func append(_ n:Int){
            let p=TrackingPoint(id:n,timestamp:Double(n)/100,source:.imuFallback,x:Double(n),y:0,z:0,speed:0,
                heading:0,stepDisplacement:0,headingChange:0,distanceFromStart:0,bearingFromStart:0,cumulativeError:0,
                instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",
                latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,
                acceleration:nil,rotationRate:nil,bleDevices:nil)
            holder!.append(p,distance:Double(n))
        }
        func flush(_ w:SessionWriter,_ d:Double,finish:Bool=false) async {
            await withCheckedContinuation { c in w.flush(d,finish:finish) { c.resume() } }
        }
        append(1)
        await flush(holder!,1)
        var db:OpaquePointer?
        precondition(sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE,nil)==SQLITE_OK)
        let initial=SessionWriter.read(db)
        precondition(initial?.endTime==nil && initial?.points.map(\.id)==[1])
        precondition(sqlite3_exec(db,"BEGIN EXCLUSIVE",nil,nil,nil)==SQLITE_OK)
        append(2);await flush(holder!,2)
        precondition(flag.count>0)
        precondition(sqlite3_exec(db,"ROLLBACK",nil,nil,nil)==SQLITE_OK)
        append(3);await flush(holder!,3,finish:true)
        let result=SessionWriter.read(db)
        precondition(result?.endTime != nil && result?.points.map(\.id)==[1,2,3] && result?.totalDistance==3)
        await flush(holder!,999,finish:true)
        precondition(SessionWriter.read(db)?.totalDistance==3)
        holder=nil
        sqlite3_close(db)
        let source=try Data(contentsOf:url)
        let colliding=SessionWriter(meta,format:.sqlite,id:id,directory:directory)
        let denied=Flag(); colliding.onError={_ in denied.note()}
        await flush(colliding,999,finish:true)
        let preserved=try Data(contentsOf:url)
        precondition(denied.count>0 && source==preserved)
        print("PASS SQLite acknowledged interrupted prefix, real exclusive-lock rejection/ordered retry, stale close and existing archive byte preservation")
    }

    static func verifyUnplottedSample(_ meta:SessionMetadata) async throws {
        let id=UUID(), writer=SessionWriter(meta,format:.sqlite,id:id)
        defer { try? FileManager.default.removeItem(at:writer.url) }
        writer.onError={ fatalError($0) }
        for n in 0..<5000 {
            let p=TrackingPoint(id:n,timestamp:Double(n)/100,source:.pedometerPDR,x:Double(n),y:0,z:0,speed:1,
                heading:0,stepDisplacement:1,headingChange:0,distanceFromStart:Double(n),bearingFromStart:0,
                cumulativeError:0,instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,
                slamConfidence:"-",latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,
                acceleration:nil,rotationRate:nil,bleDevices:nil)
            writer.append(p,distance:Double(n))
        }
        await withCheckedContinuation { c in writer.flush(4999,finish:true) { c.resume() } }
        var db:OpaquePointer?, pages=[SessionWriter.SamplePage]()
        precondition(sqlite3_open_v2(writer.url.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK)
        var mapOrdinals=0, sawThirteenth=false
        let preview=SessionWriter.read(db,onPoint:{ p in
            mapOrdinals += 1; if p.id==13 { sawThirteenth=true }
        },onPage:{ pages.append($0) })
        precondition(mapOrdinals==5000 && sawThirteenth)
        sqlite3_close(db)
        precondition(preview?.id==id && preview?.points.contains(where:{ $0.id==13 })==false)
        let originals=SessionWriter.samples(in:writer.url,pages:pages,id:id,rebase:nil)
        precondition(originals.count==5000 && originals.sample(13)?.id==13 && originals.index(forID:13)==13)
        precondition(originals.originalOrdinal(forConfirmedID:800)==801)
        precondition(originals.originalOrdinal(forConfirmedID:13)==14)
        precondition(originals.originalOrdinal(forConfirmedID:nil)==nil && originals.originalOrdinal(forConfirmedID:5080)==nil)
        let goal=PersonalRouteGoal(archive:id,samples:originals,index:13)
        let geometry=goal.candidatePath(epoch:id,recordedID:800,endpoint:false,origin:Vector(800,0,0))
        precondition(geometry?.first==Vector(13,0,0) && geometry?.last==Vector(800,0,0))
        print("PASS 5000 original SQLite samples: choose unplotted #14, recover ordered segment across chunks")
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
