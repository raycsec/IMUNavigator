import Foundation

/// One owner (writer or recovery pass) for a logical trip UUID in this app process.
/// The final file does not exist when recording starts. Its URL spelling is not an
/// identity: Foundation can enumerate directory-typed journal URLs via another
/// parent alias, such as /private/var vs /var. A copied trip with the same UUID is
/// conservatively deferred until its live owner is done. Independent trips never block.
nonisolated final class TripArchiveLease: @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var busy = Set<UUID>()
    private let id:UUID
    private init(_ id:UUID) { self.id=id }

    static func acquire(_ id:UUID)->TripArchiveLease? {
        lock.lock(); defer { lock.unlock() }
        guard busy.insert(id).inserted else { return nil }
        return TripArchiveLease(id) // Only successful reservations create release tokens.
    }
    deinit {
        Self.lock.lock(); Self.busy.remove(id); Self.lock.unlock()
    }
}

/// A JSON trip stays JSON. Each checkpoint is a whole, immutable JSON chunk. One bounded
/// chunk at a time is streamed into the original interchange format on stop or after relaunch.
/// No location, motion or scan fields are added to the caller's recording policy.
nonisolated final class TripArchiveJournal {
    let final: URL
    let journal: URL
    private var owned = false
    private let fm = FileManager.default
    private static let limit = 32 * 1024 * 1024

    // CRC-32 detects accidental byte damage, not deliberate modification. Keeping it in
    // the immutable filename leaves each small checkpoint readable as ordinary UTF-8 JSON.
    private static let crcTable:[UInt32]=(0..<256).map { i in
        var x=UInt32(i)
        for _ in 0..<8 { x = (x & 1 != 0 ? 0xedb88320 : 0) ^ (x>>1) }
        return x
    }
    private static func checksum(_ data:Data)->String {
        let crc=data.withUnsafeBytes { (b:UnsafeRawBufferPointer)->UInt32 in
            var c=UInt32.max
            for byte in b { c=crcTable[Int(UInt8(truncatingIfNeeded:c)^byte)] ^ (c>>8) }
            return ~c
        }
        return String(format:"%08x",crc)
    }
    init(_ url: URL) {
        final = url
        journal = url.appendingPathExtension("tripjournal")
    }

    func commit(_ batch: TrackingSession, sequence: Int) throws {
        if !owned {
            guard !fm.fileExists(atPath:final.path) else { throw CocoaError(.fileWriteFileExists) }
            // No intermediates: EEXIST must fail, including another crashed writer's journal.
            try fm.createDirectory(at:journal,withIntermediateDirectories:false)
            owned = true
        }
        let bytes = try JSONEncoder().encode(batch)
        guard bytes.count <= Self.limit else { throw CocoaError(.fileReadTooLarge) }
        let temp = journal.appendingPathComponent("writing.tmp")
        // Use atomic replacement: temp could be a hard link to an already committed chunk.
        try bytes.write(to:temp,options:.atomic)
        let handle = try FileHandle(forWritingTo:temp)
        defer { try? handle.close() }
        try handle.synchronize()
        let chunk = journal.appendingPathComponent("\(sequence).\(Self.checksum(bytes)).chunk")
        try fm.linkItem(at:temp,to:chunk) // Publish once, never replace a checkpoint.
        try? fm.removeItem(at:temp)
    }

    private func sameFile(_ a:URL,_ b:URL) -> Bool {
        guard let x=try? fm.attributesOfItem(atPath:a.path),let y=try? fm.attributesOfItem(atPath:b.path),
              let xi=x[.systemFileNumber] as? NSNumber,let yi=y[.systemFileNumber] as? NSNumber,
              let xd=x[.systemNumber] as? NSNumber,let yd=y[.systemNumber] as? NSNumber else { return false }
        return xi==yi && xd==yd
    }

    func publish(id: UUID) throws {
        let out = journal.appendingPathComponent("assembling.tmp")
        if fm.fileExists(atPath:final.path) {
            // Crash between the no-clobber link and journal removal. Never adopt an unrelated file.
            guard sameFile(out,final) else { throw CocoaError(.fileWriteFileExists) }
            try retire(); return
        }
        let names = try fm.contentsOfDirectory(atPath:journal.path).filter { $0.hasSuffix(".chunk") }
        guard !names.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var index=[Int:(String,String)]()
        for name in names {
            let parts=name.split(separator:".")
            guard parts.count==3,let n=Int(parts[0]),String(n)==parts[0],n>=0,n<names.count,
                  parts[1].count==8,index[n]==nil else { throw CocoaError(.fileReadCorruptFile) }
            index[n]=(name,String(parts[1]))
        }
        try Data().write(to:out,options:.atomic)
        let file = try FileHandle(forWritingTo:out)
        defer { try? file.close() }
        let encoder=JSONEncoder(), decoder=JSONDecoder()
        var any=false, prefix:[SIMD3<Double>]?, rebase:RouteRebase?, lastID:Int?
        for seq in 0..<names.count {
            guard let (name,sum)=index[seq] else { throw CocoaError(.fileReadCorruptFile) }
            let url=journal.appendingPathComponent(name)
            let info=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true, let size=info.fileSize,size<=Self.limit else { throw CocoaError(.fileReadCorruptFile) }
            let bytes=try Data(contentsOf:url)
            guard Self.checksum(bytes)==sum else { throw CocoaError(.fileReadCorruptFile) }
            let batch=try decoder.decode(TrackingSession.self,from:bytes)
            guard batch.id==id, batch.endTime==nil || seq==names.count-1 else { throw CocoaError(.fileReadCorruptFile) }
            if seq==0 {
                try file.write(contentsOf:Data("{\"id\":\"\(id)\",\"metadata\":".utf8))
                try file.write(contentsOf:encoder.encode(batch.metadata))
                try file.write(contentsOf:Data(",\"points\":[".utf8))
            }
            if !batch.points.isEmpty {
                for p in batch.points {
                    guard lastID.map({ p.id > $0 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
                    lastID=p.id
                }
                if any { try file.write(contentsOf:Data([44])) }
                try file.write(contentsOf:encoder.encode(batch.points).dropFirst().dropLast())
                any=true
            }
            if let value=batch.prefixPath { prefix=value }
            if let value=batch.rebase { rebase=value }
            if seq==names.count-1 {
                try file.write(contentsOf:Data("],\"totalDistance\":".utf8))
                try file.write(contentsOf:encoder.encode(batch.totalDistance))
                func field<T:Encodable>(_ key:String,_ value:T?) throws {
                    if let value {
                        try file.write(contentsOf:Data(",\"\(key)\":".utf8))
                        try file.write(contentsOf:encoder.encode(value))
                    }
                }
                try field("endTime",batch.endTime) // nil on interruption: do not invent a stop time.
                try field("geoReference",batch.geoReference)
                try field("prefixPath",prefix); try field("rebase",rebase)
                try file.write(contentsOf:Data([125]))
            }
        }
        try file.synchronize(); try file.close()
        try fm.linkItem(at:out,to:final) // Same local volume; publish complete bytes without overwriting.
        try retire()
    }

    private func retire() throws {
        // Rename the *whole* committed journal before deleting. A crash during deletion cannot
        // expose a partially deleted set of chunks to the recovery pass.
        let trash=journal.appendingPathExtension("retired")
        try fm.moveItem(at:journal,to:trash)
        try? fm.removeItem(at:trash) // The acknowledged archive is already published.
    }

    /// Called off-main when History opens or refreshes. Return failures without hiding good trips.
    static func recover(in directory:URL) throws -> Int {
        let fm=FileManager.default
        var failures=0
        let items=try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)
        for entry in items {
            // Strip suffixes from the *name*, not from a directory-typed URL:
            // deletingPathExtension can leave a trailing slash on the not-yet-created .json.
            let name=entry.lastPathComponent
            let retired=name.hasSuffix(".json.tripjournal.retired")
            let suffix=retired ? ".tripjournal.retired" : ".tripjournal"
            guard retired || name.hasSuffix(".json.tripjournal") else { continue }
            let finalName=String(name.dropLast(suffix.count))
            let final=directory.appendingPathComponent(finalName,isDirectory:false)
            let fields=finalName.dropLast(".json".count).split(separator:"_")
            guard fields.count==3, fields[0]=="INS", Int(fields[1]) != nil,
                  let id=UUID(uuidString:String(fields[2])), let lease=TripArchiveLease.acquire(id) else { continue }
            defer { withExtendedLifetime(lease) {} }
            do {
                let info=try entry.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard info.isDirectory==true,info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
                if retired {
                    // Never erase a lookalike directory based on its suffix alone.
                    let old=TripArchiveJournal(final)
                    if old.sameFile(entry.appendingPathComponent("assembling.tmp"),final) { try fm.removeItem(at:entry) }
                }
                else { try TripArchiveJournal(final).publish(id:id) }
            } catch {
                // A second concurrent history refresh may have enumerated a now-retired journal.
                if fm.fileExists(atPath:entry.path) { failures+=1 }
            }
        }
        return failures
    }
}
