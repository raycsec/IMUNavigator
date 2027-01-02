import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct ArchiveRecoveryCheck {
    static let metadata=SessionMetadata(startTime:Date(timeIntervalSince1970:1700000000),recordingMode:"Time",timeInterval:0,spaceInterval:0,initialLatitude:nil,initialLongitude:nil,initialBarometerAlt:nil)
    static let id=UUID(uuidString:"07BE07BE-4270-4270-8000-000000000001")!
    static let fm=FileManager.default
    static func point(_ n:Int)->TrackingPoint {
        .init(id:n,timestamp:Double(n)/100,source:.pedometerPDR,x:Double(n),y:0,z:1,speed:1,heading:80,stepDisplacement:1,headingChange:0,distanceFromStart:Double(n),bearingFromStart:80,cumulativeError:0,instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"-",gapSeconds:n==4 ? 5 : nil,latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,rotationRate:nil,bleDevices:nil)
    }
    static func check(_ condition:@autoclosure () throws -> Bool,_ message:String) throws {
        if try !condition() { fatalError(message) }
    }
    static func flush(_ writer:SessionWriter,_ distance:Double,_ finish:Bool=false) async {
        await withCheckedContinuation { c in writer.flush(distance,finish:finish,end:Date(timeIntervalSince1970:1700000100)) { c.resume() } }
    }
    static func chunk(_ n:Int,in dir:URL) throws->URL? {
        try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
            .first { $0.lastPathComponent.hasPrefix("\(n).") && $0.pathExtension=="chunk" }
    }
    static func session(_ url:URL)throws->TrackingSession {
        try JSONDecoder().decode(TrackingSession.self,from:Data(contentsOf:url))
    }

    static func main() async throws {
        let args=CommandLine.arguments
        if args.count==3 && args[1]=="--recover-sqlite" {
            let dir=URL(fileURLWithPath:args[2],isDirectory:true)
            try check(try SessionWriter.recoverArchives(in:dir)==0,"SQLite hot rollback did not recover")
            return
        }
        if args.count==3 && args[1]=="--crash" {
            let dir=URL(fileURLWithPath:args[2],isDirectory:true)
            let w=SessionWriter(metadata,format:.json,id:id,directory:dir)
            w.onError={fatalError($0)}
            w.prefixPath=[SIMD3(5,0,0)];w.rebase=RouteRebase(lastID:2,shift:SIMD3(2,3,0))
            for i in 1...6 { w.append(point(i),distance:Double(i)) }
            await flush(w,6)
            for _ in 0..<5 {
                try check(try TripArchiveJournal.recover(in:dir)==0 && !fm.fileExists(atPath:w.url.path),"active trip exposed after repeated refresh")
            }
            w.append(point(7),distance:7) // deliberately uncommitted
            _exit(86) // no Swift teardown, stop notification, footer or finish callback
        }
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        let proc=Process()
        proc.executableURL=URL(fileURLWithPath:args[0])
        proc.arguments=["--crash",dir.path]
        try proc.run();proc.waitUntilExit();precondition(proc.terminationStatus==86)
        let final=dir.appendingPathComponent("INS_1700000000_\(id).json"), journal=TripArchiveJournal(final).journal
        guard let last=try chunk(1,in:journal) else { fatalError("missing committed second chunk") }
        let saved=try Data(contentsOf:last)
        // A torn temp is NOT a committed record; a damaged committed chunk is an explicit error.
        try Data([0x7B,0x00]).write(to:journal.appendingPathComponent("writing.tmp"),options:.atomic)
        try saved.prefix(33).write(to:last)
        try check(try TripArchiveJournal.recover(in:dir)==1,"truncated committed batch accepted")
        try check(!fm.fileExists(atPath:final.path) && (try Data(contentsOf:last)).count==33,"damaged input destroyed/published")
        var altered=try sessionData(saved);altered.totalDistance=16
        try JSONEncoder().encode(altered).write(to:last)
        try check(try TripArchiveJournal.recover(in:dir)==1 && !fm.fileExists(atPath:final.path),"valid-JSON bit damage passed checksum")
        try saved.write(to:last)
        let miss=journal.appendingPathComponent("2."+last.lastPathComponent.dropFirst(2))
        try fm.moveItem(at:last,to:miss)
        try check(try TripArchiveJournal.recover(in:dir)==1 && !fm.fileExists(atPath:final.path),"hole silently skipped")
        try fm.moveItem(at:miss,to:last)
        let sentinel=Data("existing trip".utf8)
        try sentinel.write(to:final)
        try check(try TripArchiveJournal.recover(in:dir)==1 && Data(contentsOf:final)==sentinel && fm.fileExists(atPath:last.path),"clobbered an existing trip")
        try fm.removeItem(at:final)
        async let first=Task.detached { try TripArchiveJournal.recover(in:dir) }.value
        async let second=Task.detached { try TripArchiveJournal.recover(in:dir) }.value
        let counts=try await [first,second]
        try check(counts==[0,0],"racing recovery failed")
        let s=try session(final)
        try check(s.id==id && s.endTime==nil && s.points.map(\.id)==Array(1...6) && s.totalDistance==6,"wrong recovered cutoff")
        try check(s.points[3].gapSeconds==5 && s.prefixPath==[SIMD3(5,0,0)] && s.preview(s.points[0]).x==3,"lost discontinuity or frame metadata")
        try check(s.geoReference==nil && s.points.allSatisfy { $0.latitude==nil && $0.acceleration==nil && $0.bleDevices==nil },"privacy fields invented")
        let good=try Data(contentsOf:final)
        try check(try TripArchiveJournal.recover(in:dir)==0 && Data(contentsOf:final)==good && !fm.fileExists(atPath:journal.path),"not idempotent")
        print("PASS separate process exited without finish: recovery found exactly 6 committed points; retained gap, metadata and nil end, excluded RAM-only point; concurrent recovery and repeat safe")
        print("PASS truncated, missing chunk and destination collision refuse publication; evidence preserved; retry recovered the original trip")
        // Crash after publishing the complete inode but before retiring the journal.
        try fm.createDirectory(at:journal,withIntermediateDirectories:false)
        try fm.linkItem(at:final,to:journal.appendingPathComponent("assembling.tmp"))
        try check(try TripArchiveJournal.recover(in:dir)==0 && Data(contentsOf:final)==good && !fm.fileExists(atPath:journal.path),"published link was duplicated or lost")
        print("PASS crash between publication and cleanup reconciled using the published inode")
        try await retries(in:dir)
        try await sparse(in:dir)
    }

    static func sessionData(_ bytes:Data) throws->TrackingSession { try JSONDecoder().decode(TrackingSession.self,from:bytes) }

    static func retries(in dir:URL) async throws {
        let root=dir.appendingPathComponent("temporarily-unavailable",isDirectory:true)
        let w=SessionWriter(metadata,format:.json,directory:root)
        let errors=ErrorCounter()
        w.onError={_ in errors.increment()}
        w.append(point(1),distance:1); w.append(point(2),distance:2)
        await flush(w,2)
        try check(errors.count>0 && !fm.fileExists(atPath:w.url.path),"initial write failure not reported")
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        await flush(w,2)
        w.append(point(3),distance:3)
        let existing=Data("do not replace".utf8)
        try existing.write(to:w.url)
        let previousErrors=errors.count
        await flush(w,3,true)
        try check(errors.count>previousErrors && Data(contentsOf:w.url)==existing,"failed finalization hidden or destructive")
        try fm.removeItem(at:w.url)
        await flush(w,999,true) // frozen final batch, no new footer distance or duplicate points
        let data=try Data(contentsOf:w.url)
        let s=try session(w.url)
        try check(s.points.map(\.id)==[1,2,3] && s.totalDistance==3 && s.endTime==Date(timeIntervalSince1970:1700000100),"bad retry order or footer")
        w.append(point(4),distance:4)
        await flush(w,4);await flush(w,4,true)
        try check(try Data(contentsOf:w.url)==data,"stale close appended")
        let competing=SessionWriter(metadata,format:.json,id:s.id,directory:root)
        let blocked=ErrorCounter();competing.onError={_ in blocked.increment()}
        competing.append(point(100),distance:100);await flush(competing,100,true)
        try check(blocked.count>0 && Data(contentsOf:w.url)==data,"second writer overwrote trip")
        print("PASS real initial write failure + later publish failure: retained batches, exact-once close retry, stale calls and duplicate writer cannot alter existing file")
    }

    static func sparse(in dir:URL) async throws {
        let w=SessionWriter(metadata,format:.json,directory:dir)
        w.onError={fatalError($0)}
        w.append(point(1),distance:1);w.append(point(2),distance:2)
        let journal=TripArchiveJournal(w.url).journal
        var idle:URL?
        for _ in 0..<120 {
            if let file=try? chunk(1,in:journal) { idle=file; break }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard let idle else { fatalError("idle batch missing") }
        try check(try session(idle).points.map(\.id)==[2],"idle checkpoint did not commit without a new sensor event")
        await flush(w,2,true)
        print("PASS sparse-distance timer committed the last pending point before stop without requiring another callback")
    }

    nonisolated final class ErrorCounter: @unchecked Sendable {
        private let lock=NSLock()
        private var value=0
        func increment() { lock.withLock { value+=1 } }
        var count:Int { lock.withLock { value } }
    }
}
