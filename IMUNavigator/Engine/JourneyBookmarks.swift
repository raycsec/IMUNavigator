import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One explicitly saved, reusable point along each personal walk. A hard link
/// retains the *existing* protected map. No depth/video or second map is written.
enum JourneyBookmarks {
    private nonisolated static let lock = NSLock()
    nonisolated static let byteLimit = 64 * 1024 * 1024
    nonisolated static let countLimit = 8

    nonisolated static func url(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("plist")
    }

    private nonisolated static func size(of url: URL) -> Int? {
        guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        return info.fileSize
    }

    nonisolated static func contains(_ id: UUID, in directory: URL) -> Bool {
        guard let n = size(of:url(id,in:directory)) else { return false }
        return (1...byteLimit).contains(n)
    }

    nonisolated static func remove(_ id: UUID, in directory: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        let file = url(id,in:directory)
        do { try FileManager.default.removeItem(at:file) }
        catch let err as CocoaError where err.code == .fileNoSuchFile { }
    }

    /// Validate and stage before atomic publication. Never replace a good
    /// checkpoint with an invalid file or silently fall back to copying it.
    nonisolated static func retain(_ source: URL, id: UUID, in directory: URL,
                                   maxBytes: Int = byteLimit, maxCount: Int = countLimit) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let n = size(of:source), n > 0, n <= maxBytes, maxCount > 0 else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        let staged = directory.appendingPathComponent(".incoming-" + UUID().uuidString)
        defer { try? fm.removeItem(at:staged) }
        // Use POSIX link directly: a copy fallback could double a large archive.
        guard link(source.path,staged.path) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        let destination = url(id,in:directory)
        guard rename(staged.path,destination.path) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]
        let files = try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:Array(keys))
        var entries = [(URL,Date,Int)]()
        for file in files where file != destination && file != staged {
            guard let info = try? file.resourceValues(forKeys:keys), info.isRegularFile == true,
                  info.isSymbolicLink != true else { continue }
            if file.lastPathComponent.hasPrefix(".incoming-") {
                // Under the same lock all other stage names came from a stopped process.
                try fm.removeItem(at:file)
                continue
            }
            guard file.pathExtension == "plist", UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil,
                  let bytes = info.fileSize else { continue }
            entries.append((file,info.contentModificationDate ?? .distantPast,bytes))
        }
        var bytes = n, count = 1
        for (file,_,length) in entries.sorted(by:{ $0.1 == $1.1 ? $0.0.lastPathComponent < $1.0.lastPathComponent : $0.1 > $1.1 }) {
            if count < maxCount, length > 0, length <= maxBytes-bytes { count += 1; bytes += length }
            else { try fm.removeItem(at:file) }
        }
    }
}
