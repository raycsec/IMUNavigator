import Foundation
import SQLite3

nonisolated final class SessionWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.raysec.archive", qos: .utility)
    let url: URL
    private let json: Bool
    private let metadata: SessionMetadata
    private let id = UUID()
    var geoReference: GeoReference?
    var prefixPath: [SIMD3<Double>]?
    var rebase: RouteRebase?
    private var pending = [TrackingPoint]()
    private var hasWritten = false
    private var wrotePoints = false
    private var failed = false
    var onError: ((String) -> Void)?

    init(_ metadata: SessionMetadata, format: StorageFormat) {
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

    static func read(_ db: OpaquePointer?) -> TrackingSession? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,"SELECT payload FROM chunks ORDER BY rowid",-1,&stmt,nil) == SQLITE_OK else { return nil }
        var result: TrackingSession?
        var preview = [TrackingPoint]()
        var strideSize = 1
        var index = 0
        var tail: TrackingPoint?
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, let ptr = sqlite3_column_blob(stmt,0) else { return nil }
            let data = NSData(bytes:ptr,length:Int(sqlite3_column_bytes(stmt,0)))
            guard let raw = try? data.decompressed(using:.lzfse),
                  let batch = try? JSONDecoder().decode(TrackingSession.self,from:raw as Data) else { return nil }
            let prefix = batch.prefixPath ?? result?.prefixPath
            let rebase = batch.rebase ?? result?.rebase
            result = batch
            result?.prefixPath = prefix
            result?.rebase = rebase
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
}
