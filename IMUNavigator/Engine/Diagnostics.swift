import Foundation

nonisolated final class Diagnostics: @unchecked Sendable {
    static let shared = Diagnostics()
    private let queue = DispatchQueue(label:"com.raysec.diagnostics",qos:.utility)
    private let folder: URL
    private let fm = FileManager.default
    private var handle: FileHandle?
    private var session = ""
    private var part = 0
    private var bytes = 0
    private var pending = Data()
    private var lastFlush = 0.0
    private var failure: String?
    private var limit: Int {
        let value = UserDefaults.standard.integer(forKey:"diagnosticMB")
        return ([8,24,64].contains(value) ? value : 24)*1024*1024
    }

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("RaysecLogs",isDirectory:true)) {
        self.folder = folder
        queue.async {
            self.prepare()
            self.prune()
            for url in (try? self.fm.contentsOfDirectory(at:self.fm.temporaryDirectory,includingPropertiesForKeys:nil)) ?? []
                where url.lastPathComponent.hasPrefix("Raysec-") && url.pathExtension=="zip" {
                try? self.fm.removeItem(at:url)
            }
        }
    }

    private func prepare() {
        do {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = folder
            try url.setResourceValues(values)
        } catch { failure = error.localizedDescription }
    }

    private func files() -> [URL] {
        let list = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey])
        return (list ?? []).filter { $0.pathExtension=="jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func prune() {
        let days = UserDefaults.standard.integer(forKey:"diagnosticDays")
        let cutoff = Date().addingTimeInterval(-86400*Double([1,3,7,14,30].contains(days) ? days : 7))
        var total = 0
        for file in files() {
            let meta = try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
            let size = meta?.fileSize ?? 0
            if total+size>limit || (meta?.contentModificationDate ?? Date())<cutoff {
                try? fm.removeItem(at:file)
            } else { total += size }
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        defer { pending.removeAll(keepingCapacity:true) }
        do {
            if bytes+pending.count>524288 { try handle?.close(); handle = nil; bytes = 0; part += 1 }
            if handle == nil {
                let url = folder.appendingPathComponent(session+String(format:"_%06d.jsonl",part))
                if !fm.fileExists(atPath:url.path) { try Data().write(to:url,options:.atomic) }
                handle = try FileHandle(forWritingTo:url)
                try handle?.seekToEnd()
            }
            try handle?.write(contentsOf:pending)
            bytes += pending.count
            lastFlush = ProcessInfo.processInfo.systemUptime
            prune()
        } catch { failure = error.localizedDescription }
    }

    func begin(_ id: UUID) {
        queue.async {
            self.flush()
            try? self.handle?.close()
            self.handle = nil
            self.part = 0
            self.bytes = 0
            self.session = "\(Int(Date().timeIntervalSince1970*1000))_\(id.uuidString)"
            self.prepare()
            self.prune()
        }
    }

    func event(_ name: String, _ fields: [String:String] = [:], sync: Bool = false) {
        let wall = Date().timeIntervalSince1970
        let time = ProcessInfo.processInfo.systemUptime
        queue.async {
            guard !self.session.isEmpty else { return }
            var record = fields
            record["event"] = name
            record["unix_s"] = String(format:"%.3f",wall)
            record["uptime_s"] = String(format:"%.3f",time)
            if let data = try? JSONEncoder().encode(record) {
                self.pending.append(data)
                self.pending.append(10)
            }
            if sync || self.pending.count>8192 || time-self.lastFlush>=5 { self.flush() }
            if sync { try? self.handle?.synchronize() }
        }
    }

    func barrier(_ done: @escaping @MainActor @Sendable () -> Void) {
        queue.async { self.flush(); DispatchQueue.main.async { done() } }
    }

    func summary(clear: Bool = false) async -> String {
        await withCheckedContinuation { c in
            queue.async {
                self.flush()
                if clear {
                    try? self.handle?.close()
                    self.handle = nil
                    self.failure = nil
                    self.part += 1
                    self.bytes = 0
                    for file in self.files() { try? self.fm.removeItem(at:file) }
                }
                self.prune()
                let urls = self.files()
                let size = urls.reduce(0) { $0+((try? $1.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) }
                c.resume(returning:self.failure ?? LF("%d 个分片",Int32(urls.count))+" · "+ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file))
            }
        }
    }

    func export(all: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.flush()
                self.prune()
                let dir = self.fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                defer { try? self.fm.removeItem(at:dir) }
                do {
                    let files = self.files()
                    guard let newest = files.first else { throw CocoaError(.fileNoSuchFile) }
                    try self.fm.createDirectory(at:dir,withIntermediateDirectories:true)
                    let key = newest.lastPathComponent.split(separator:"_").prefix(2).joined(separator:"_")
                    for file in files where all || file.lastPathComponent.hasPrefix(key) {
                        try self.fm.copyItem(at:file,to:dir.appendingPathComponent(file.lastPathComponent))
                    }
                    let note = "Raysec diagnostics v1\nJSON Lines · unix_s UTC / uptime_s monotonic\nIMU Hz, velocity m/s, residual m/s, heading degrees, acceleration m/s², gap seconds.\nModel scores are estimates. No camera frames, maps, device identifiers or GNSS coordinates."
                    try note.write(to:dir.appendingPathComponent("README.txt"),atomically:true,encoding:.utf8)
                    let archive = self.fm.temporaryDirectory.appendingPathComponent("Raysec-\(UUID().uuidString).zip")
                    var coordination: NSError?
                    var copyError: Error?
                    NSFileCoordinator().coordinate(readingItemAt:dir,options:.forUploading,error:&coordination) { snapshot in
                        do { try self.fm.copyItem(at:snapshot,to:archive) } catch { copyError = error }
                    }
                    if let error = coordination ?? (copyError as NSError?) { throw error }
                    guard self.fm.fileExists(atPath:archive.path) else { throw CocoaError(.fileReadUnknown) }
                    continuation.resume(returning:archive)
                } catch { continuation.resume(throwing:error) }
            }
        }
    }
}
