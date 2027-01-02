import Foundation
#if canImport(Compression) && canImport(SQLite3)
import Compression
#endif
#if canImport(SQLite3)
import SQLite3
#endif

nonisolated final class SessionWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.raysec.archive", qos: .utility)
    let url: URL
    private let json: Bool
    private let metadata: SessionMetadata
    private let id: UUID
    // Serialize producer snapshots too: a stale close racing a timer or append cannot append
    // behind the close marker. Disk I/O and user callbacks never run under this lock.
    private let producer=NSLock()
    private var geo:GeoReference?, prefix:[SIMD3<Double>]?, transform:RouteRebase?
    var geoReference:GeoReference? {
        get { producer.withLock { geo } } set { producer.withLock { geo=newValue } }
    }
    var prefixPath:[SIMD3<Double>]? {
        get { producer.withLock { prefix } } set { producer.withLock { prefix=newValue } }
    }
    var rebase:RouteRebase? {
        get { producer.withLock { transform } } set { producer.withLock { transform=newValue } }
    }
    private var pending = [TrackingPoint]()
    private var first = true, closing = false
    private var timer: DispatchWorkItem?
    private var lastDistance = 0.0
    private var errorHandler:((String)->Void)?
    var onError:((String)->Void)? {
        get { producer.withLock { errorHandler } } set { producer.withLock { errorHandler=newValue } }
    }

    // Disk-queue state. Don't dequeue a batch until its atomic commit succeeds.
    private let lease: TripArchiveLease?
    private let journal: TripArchiveJournal
    private var backlog = [TrackingSession]()
    private var sequence = 0, stalled = false, sealed = false, completed = false
    private var sqliteIdentity: NSNumber?

    init(_ metadata: SessionMetadata, format: StorageFormat, id: UUID = UUID(),
         directory: URL = .documentsDirectory) {
        self.id = id
        self.metadata = metadata
        json = format == .json
        let name = "INS_\(Int(metadata.startTime.timeIntervalSince1970))_\(id.uuidString)"
        url = directory.appendingPathComponent(name).appendingPathExtension(json ? "json" : "sqlite")
        journal = TripArchiveJournal(url)
        lease = TripArchiveLease.acquire(id)
    }

    func append(_ point: TrackingPoint, distance: Double) {
        producer.lock(); defer { producer.unlock() }
        guard !closing else { return }
        pending.append(point)
        lastDistance = distance
        if first || pending.count >= 256 || point.timestamp - (pending.first?.timestamp ?? 0) >= 3 {
            first = false
            enqueue(distance,finish:false,end:Date(),retry:false,completion:nil)
        } else if timer == nil {
            // Sparse distance-triggered recording may never receive a second point. Do not
            // wait indefinitely for it. Suspension can still prevent delivery of this timer.
            let job=DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.producer.lock(); defer { self.producer.unlock() }
                guard !self.closing,!self.pending.isEmpty else { return }
                self.enqueue(self.lastDistance,finish:false,end:Date(),retry:false,completion:nil)
            }
            timer=job
            DispatchQueue.main.asyncAfter(deadline:.now()+3,execute:job)
        }
    }

    func flush(_ distance: Double, finish: Bool = false, end: Date = Date(), completion: (() -> Void)? = nil) {
        producer.lock(); defer { producer.unlock() }
        enqueue(distance,finish:finish,end:end,retry:true,completion:completion)
    }

    private func enqueue(_ distance: Double,finish: Bool,end: Date,retry: Bool,completion:(() -> Void)?) {
        timer?.cancel(); timer=nil
        var snapshot:TrackingSession?
        if !closing {
            snapshot = TrackingSession(id:id,metadata:metadata,endTime:finish ? end : nil,
                points:pending,totalDistance:distance,geoReference:geo,prefixPath:prefix,rebase:transform)
            pending=[]
            prefix=nil; transform=nil // Changes travel with their batch, including across a retry.
            closing=finish
        }
        let batch=snapshot
        queue.async {
            defer { DispatchQueue.main.async { completion?() } }
            guard !self.completed else { return }
            if let batch { self.backlog.append(batch) }
            guard !self.stalled || retry else { return }
            func commit() throws {
                guard self.lease != nil else { throw CocoaError(.fileWriteFileExists) }
                while let next=self.backlog.first {
                    if self.json { try self.journal.commit(next,sequence:self.sequence) }
                    else { try self.insert(next) }
                    self.sequence+=1
                    self.sealed=next.endTime != nil
                    self.backlog.removeFirst()
                }
                if self.sealed {
                    if self.json { try self.journal.publish(id:self.id) }
                    self.completed=true
                }
            }
            do {
                // A transient lock or disk/protection error must not silently discard the failed
                // batch. A final flush makes one bounded retry, always from the first uncommitted item.
                do { try commit() }
                catch { guard finish else { throw error }; try commit() }
                self.stalled=false
            } catch {
                let report = !self.stalled || finish
                self.stalled=true
                if report { DispatchQueue.main.async { self.onError?(error.localizedDescription) } }
            }
        }
    }

    /// Read-only history must not be the first connection to a hot rollback journal.
    /// Let SQLite itself recover a killed transaction on its original database; never open
    /// with CREATE, delete a journal by hand, or write new records here.
    static func recoverArchives(in root:URL) throws -> Int {
        // Resolve the caller's directory, not its entries: Foundation may return an empty
        // enumeration when the final directory component itself is a symlink. Per-entry
        // symlinks are still rejected, and ownership uses the UUID, not this path spelling.
        let directory=root.resolvingSymlinksInPath()
        var failures=try TripArchiveJournal.recover(in:directory)
        #if canImport(SQLite3)
        let fm=FileManager.default
        let files=try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        for journal in files where journal.lastPathComponent.hasSuffix(".sqlite-journal") {
            let name=String(journal.lastPathComponent.dropLast("-journal".count))
            let url=directory.appendingPathComponent(name,isDirectory:false)
            let fields=url.deletingPathExtension().lastPathComponent.split(separator:"_")
            guard fields.count==3,fields[0]=="INS",Int(fields[1]) != nil,let id=UUID(uuidString:String(fields[2])),
                  let lease=TripArchiveLease.acquire(id) else { continue }
            defer { withExtendedLifetime(lease) {} }
            do {
                // A concurrent refresh may have already performed the rollback.
                if !fm.fileExists(atPath:journal.path) { continue }
                for item in [url,journal] {
                    let info=try item.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    guard info.isRegularFile==true,info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
                }
                var db:OpaquePointer?
                defer { sqlite3_close(db) }
                guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE,nil)==SQLITE_OK,
                      sqlite3_busy_timeout(db,250)==SQLITE_OK,
                      sqlite3_exec(db,"SELECT 1 FROM sqlite_master LIMIT 1",nil,nil,nil)==SQLITE_OK
                else { throw CocoaError(.fileReadUnknown) }
            } catch {
                if fm.fileExists(atPath:journal.path) { failures+=1 }
            }
        }
        #endif
        return failures
    }

    private func insert(_ batch: TrackingSession) throws {
        #if canImport(Compression) && canImport(SQLite3)
        let data = try (JSONEncoder().encode(batch) as NSData).compressed(using:.lzfse)
        let fm=FileManager.default
        if sqliteIdentity == nil {
            // sqlite3_open(CREATE) would silently append to an unrelated archive with this name.
            try Data().write(to:url,options:.withoutOverwriting)
            sqliteIdentity = try fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber
        }
        guard let sqliteIdentity, try fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber == sqliteIdentity else { throw CocoaError(.fileWriteUnknown) }
        var db: OpaquePointer?
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READWRITE,nil) == SQLITE_OK,
              sqlite3_busy_timeout(db,250) == SQLITE_OK,
              sqlite3_exec(db,"PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS chunks(payload BLOB NOT NULL)",nil,nil,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,"INSERT INTO chunks(rowid,payload) VALUES (?,?)",-1,&stmt,nil) == SQLITE_OK,
              sqlite3_bind_int64(stmt,1,Int64(sequence)+1) == SQLITE_OK,
              sqlite3_bind_blob(stmt,2,data.bytes,Int32(data.length),unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    #if canImport(Compression) && canImport(SQLite3)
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
    static func read(_ db: OpaquePointer?, onPoint: ((TrackingPoint) -> Void)? = nil, onPage: ((SamplePage) -> Void)? = nil) -> TrackingSession? {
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
                onPoint?(point) // before ordinal thinning: preserve missing fixes and coordinate breaks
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

    #endif
}
