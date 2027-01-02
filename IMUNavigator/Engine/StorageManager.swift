import Foundation
import Compression
import SQLite3

nonisolated final class SessionWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.raysec.archive", qos: .utility)
    let url: URL
    private let json: Bool
    private let metadata: SessionMetadata
    private let id: UUID
    var geoReference: GeoReference?
    var prefixPath: [SIMD3<Double>]?
    var rebase: RouteRebase?
    private var pending = [TrackingPoint]()
    private var hasWritten = false
    private var wrotePoints = false
    private var failed = false
    var onError: ((String) -> Void)?

    init(_ metadata: SessionMetadata, format: StorageFormat, id: UUID = UUID()) {
        self.id = id
        self.metadata = metadata
        json = format == .json
        let name = "INS_\(Int(metadata.startTime.timeIntervalSince1970))_\(id.uuidString)"
        url = URL.documentsDirectory.appendingPathComponent(name).appendingPathExtension(json ? "json" : "sqlite")
    }

    func append(_ point: TrackingPoint, distance: Double) {
        pending.append(point)
        if pending.count >= 256 || point.timestamp - (pending.first?.timestamp ?? 0) >= 3 {
            flush(distance)
        }
    }

    func flush(_ distance: Double, finish: Bool = false, end: Date = Date(), completion: (() -> Void)? = nil) {
        let batch = TrackingSession(id:id, metadata:metadata, endTime:finish ? end : nil,
                                    points:pending, totalDistance:distance,geoReference:geoReference,
                                    prefixPath:prefixPath,rebase:rebase)
        if !json { prefixPath = nil; rebase = nil }
        pending = []
        queue.async {
            defer { DispatchQueue.main.async { completion?() } }
            guard !self.failed else { return }
            do {
                if self.json { try self.writeJSON(batch) }
                else { try self.insert(batch) }
                self.hasWritten = true
            } catch {
                self.failed = true
                DispatchQueue.main.async { self.onError?(error.localizedDescription) }
            }
        }
    }

    private func writeJSON(_ batch: TrackingSession) throws {
        let encoder = JSONEncoder()
        let temp = url.appendingPathExtension("partial")
        if !hasWritten {
            var header = Data("{\"id\":\"\(id)\",\"metadata\":".utf8)
            header.append(try encoder.encode(metadata))
            header.append(Data(",\"points\":[".utf8))
            try header.write(to:temp,options:.atomic)
        }
        let file = try FileHandle(forWritingTo:temp)
        defer { try? file.close() }
        try file.seekToEnd()
        if !batch.points.isEmpty {
            if wrotePoints { try file.write(contentsOf:Data(",".utf8)) }
            wrotePoints = true
            try file.write(contentsOf:encoder.encode(batch.points).dropFirst().dropLast())
        }
        if let end = batch.endTime {
            var footer = Data("],\"totalDistance\":\(batch.totalDistance),\"endTime\":\(end.timeIntervalSinceReferenceDate)".utf8)
            func append<T: Encodable>(_ key: String, _ value: T?) throws {
                if let value {
                    footer.append(Data(",\"\(key)\":".utf8))
                    footer.append(try encoder.encode(value))
                }
            }
            try append("geoReference",batch.geoReference)
            try append("prefixPath",batch.prefixPath)
            try append("rebase",batch.rebase)
            footer.append(125)
            try file.write(contentsOf:footer)
            try file.close()
            try FileManager.default.moveItem(at:temp,to:url)
        }
    }

    private func insert(_ batch: TrackingSession) throws {
        let data = try (JSONEncoder().encode(batch) as NSData).compressed(using:.lzfse)
        var db: OpaquePointer?
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        guard sqlite3_open(url.path,&db) == SQLITE_OK,
              sqlite3_exec(db,"CREATE TABLE IF NOT EXISTS chunks(payload BLOB NOT NULL)",nil,nil,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,"INSERT INTO chunks VALUES (?)",-1,&stmt,nil) == SQLITE_OK,
              sqlite3_bind_blob(stmt,1,data.bytes,Int32(data.length),unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
    }

    private struct Header: Decodable { let id: UUID }

    private static func chunk(_ stmt: OpaquePointer?, limit: Int) -> Data? {
        let count = Int(sqlite3_column_bytes(stmt,0))
        guard count>0, count<=limit, let blob = sqlite3_column_blob(stmt,0) else { return nil }
        var capacity = min(limit+1,max(64*1024,count*4))
        while true {
            var data = Data(count:capacity)
            let size = data.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                compression_decode_buffer(out.baseAddress!.assumingMemoryBound(to:UInt8.self),capacity,
                                          blob.assumingMemoryBound(to:UInt8.self),count,nil,COMPRESSION_LZFSE)
            }
            guard size>0, size<=limit else { return nil }
            if size<capacity {
                data.count = size
                return data
            }
            capacity = min(capacity*2,limit+1)
        }
    }

    static func archiveID(at url: URL) -> UUID? {
        let data: Data
        switch url.pathExtension.lowercased() {
        case "sqlite":
            var db: OpaquePointer?
            var stmt: OpaquePointer?
            let limit = 8*1024*1024
            defer { sqlite3_finalize(stmt); sqlite3_close(db) }
            guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK else { return nil }
            _ = sqlite3_limit(db,SQLITE_LIMIT_LENGTH,Int32(limit))
            guard sqlite3_prepare_v2(db,"SELECT payload FROM chunks ORDER BY rowid LIMIT 1",-1,&stmt,nil)==SQLITE_OK,
                  sqlite3_step(stmt)==SQLITE_ROW, let first = chunk(stmt,limit:limit) else { return nil }
            data = first
        case "json":
            guard let file = try? FileHandle(forReadingFrom:url) else { return nil }
            defer { try? file.close() }
            let limit = 64*1024
            guard let head = try? file.read(upToCount:limit+1) else { return nil }
            if head.count<=limit { data = head }
            else {
                // Close the last complete top-level field before the truncated points array.
                var quoted = false, escaped = false, depth = 0
                var end: Int?
                for (i,byte) in head.enumerated() {
                    if quoted {
                        if escaped { escaped = false }
                        else if byte == 92 { escaped = true }
                        else if byte == 34 { quoted = false }
                    } else if byte == 34 { quoted = true }
                    else if byte == 123 || byte == 91 { depth += 1 }
                    else if byte == 125 || byte == 93 { depth -= 1 }
                    else if byte == 44 && depth == 1 { end = i }
                }
                guard let end else { return nil }
                var prefix = Data(head.prefix(end))
                prefix.append(125)
                data = prefix
            }
        default: return nil
        }
        return try? JSONDecoder().decode(Header.self,from:data).id
    }

    struct SamplePage: Sendable {
        let key:Int64
        let range:Range<Int>
    }
    static func read(_ db: OpaquePointer?, onPage: ((SamplePage) -> Void)? = nil) -> TrackingSession? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,"SELECT payload,rowid FROM chunks ORDER BY rowid",-1,&stmt,nil) == SQLITE_OK else { return nil }
        var result: TrackingSession?
        var preview = [TrackingPoint]()
        var strideSize = 1
        var index = 0
        var tail: TrackingPoint?
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, let raw = chunk(stmt,limit:32*1024*1024),
                  let batch = try? JSONDecoder().decode(TrackingSession.self,from:raw as Data) else { return nil }
            if let result, result.id != batch.id { return nil }
            let prefix = batch.prefixPath ?? result?.prefixPath
            let rebase = batch.rebase ?? result?.rebase
            result = batch
            result?.prefixPath = prefix
            result?.rebase = rebase
            if !batch.points.isEmpty {
                onPage?(SamplePage(key:sqlite3_column_int64(stmt,1),range:index..<(index+batch.points.count)))
            }
            for point in batch.points {
                tail = point
                if index % strideSize == 0 { preview.append(point) }
                index += 1
                if preview.count >= 4096 {
                    strideSize *= 2
                    preview = stride(from:0,to:preview.count,by:2).map { preview[$0] }
                }
            }
        }
        if let tail, preview.last?.id != tail.id { preview.append(tail) }
        result?.points = preview
        return result
    }
    // Reopen a finished personal archive read-only; a visible preview can remain
    // 4096 points while every original ordinal has a real bounded-memory lookup.
    static func samples(in url:URL,pages:[SamplePage],id:UUID,rebase:RouteRebase?) -> PersonalRouteSamples {
        let fm=FileManager.default
        let initial=try? fm.attributesOfItem(atPath:url.path)
        let size=(initial?[.size] as? NSNumber)?.int64Value
        let inode=(initial?[.systemFileNumber] as? NSNumber)?.uint64Value
        let date=initial?[.modificationDate] as? Date
        return PersonalRouteSamples(count:pages.last?.range.upperBound ?? 0) { range, visit in
            guard !range.isEmpty else { return true }
            guard let attrs=try? FileManager.default.attributesOfItem(atPath:url.path), let size,let date,let inode,
                  (attrs[.size] as? NSNumber)?.int64Value==size,
                  (attrs[.systemFileNumber] as? NSNumber)?.uint64Value==inode,
                  attrs[.modificationDate] as? Date == date else { return false }
            var db:OpaquePointer?, stmt:OpaquePointer?
            defer { sqlite3_finalize(stmt);sqlite3_close(db) }
            guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK else { return false }
            _=sqlite3_limit(db,SQLITE_LIMIT_LENGTH,32*1024*1024)
            guard sqlite3_exec(db,"BEGIN",nil,nil,nil)==SQLITE_OK,
                  sqlite3_prepare_v2(db,"SELECT payload FROM chunks WHERE rowid=?",-1,&stmt,nil)==SQLITE_OK else { return false }
            var lo=0,hi=pages.count
            while lo<hi {
                let mid=lo+(hi-lo)/2
                if pages[mid].range.upperBound<=range.lowerBound { lo=mid+1 } else { hi=mid }
            }
            var seen=0
            for page in pages.dropFirst(lo) {
                if page.range.lowerBound>=range.upperBound { break }
                _=sqlite3_reset(stmt)
                guard sqlite3_bind_int64(stmt,1,page.key)==SQLITE_OK,sqlite3_step(stmt)==SQLITE_ROW,
                      let raw=chunk(stmt,limit:32*1024*1024),
                      let batch=try? JSONDecoder().decode(TrackingSession.self,from:raw),
                      batch.id==id,batch.points.count==page.range.count else { return false }
                for i in page.range.clamped(to:range) {
                    let p=batch.points[i-page.range.lowerBound]
                    var xyz=SIMD3(p.x,p.y,p.z)
                    if let rebase,p.id<=rebase.lastID { xyz=rebase.apply(xyz) }
                    visit(i,.init(id:p.id,point:xyz,gapBefore:p.startsNewSegment,visual:p.source == .arkitVIO && p.slamConfidence == "Normal"))
                    seen+=1
                }
            }
            return seen==range.count
        }
    }

}
