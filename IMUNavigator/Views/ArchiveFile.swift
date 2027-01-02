import Foundation

nonisolated struct ArchiveFile: Identifiable, Equatable, Sendable {
    let id: URL
    let date: Date
    let size: Int
    let modified: Date?
    /// Opaque, immutable Foundation file identity (when the volume supplies one).
    /// URL + size alone would let a same-name replacement inherit a pending delete.
    private struct Identity: @unchecked Sendable, Equatable {
        let value: NSObject
        static func == (a:Self,b:Self)->Bool { a.value.isEqual(b.value) }
    }
    private let identity: Identity?
    let name: String?
    var format: String { id.pathExtension == "sqlite" ? "SQLite" : "JSON" }

    static func legacyPartial(_ url:URL)->Bool {
        guard url.pathExtension=="partial" else { return false }
        let base=url.deletingPathExtension()
        return base.pathExtension=="json" && title(base)==nil
    }

    static func title(_ url:URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent
        let fields = stem.split(separator:"_")
        guard fields.count == 3,fields[0] == "INS",Int(fields[1]) != nil,
              UUID(uuidString:String(fields[2])) != nil else { return stem }
        return nil
    }

    static func delete(_ url:URL, expected: Self? = nil) async throws {
        try await Task.detached(priority:.utility) {
            if let expected {
                // Re-read from a fresh URL; enumerated URLs cache resource metadata.
                let fresh = URL(fileURLWithPath:url.path)
                guard expected.id == url, let actual = try snapshot(fresh), actual == expected else {
                    throw NSError(domain:"TripLibrary",code:1,userInfo:[
                        NSLocalizedDescriptionKey:L("轨迹文件已更改，请重新选择。")
                    ])
                }
            }
            let id = SessionWriter.archiveID(at:url)
            try FileManager.default.removeItem(at:url)
            if let id, Relocalization.hasEndpoint(id) || Relocalization.hasWaypoint(id) {
                let others = try ArchiveFile.read(in:url.deletingLastPathComponent())
                if !others.contains(where:{ SessionWriter.archiveID(at:$0.id)==id }) {
                    Relocalization.removeEndpoint(id)
                    try Relocalization.removeWaypoint(id)
                }
            }
        }.value
    }

    private static let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileResourceIdentifierKey,.fileSizeKey,.creationDateKey,.contentModificationDateKey]
    private static func snapshot(_ url:URL) throws -> Self? {
        guard ["sqlite","json"].contains(url.pathExtension) || legacyPartial(url) else { return nil }
        let info = try url.resourceValues(forKeys:keys)
        guard info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        return Self(id:url,date:info.creationDate ?? info.contentModificationDate ?? .distantPast,
                    size:info.fileSize ?? 0,modified:info.contentModificationDate,
                    identity:(info.fileResourceIdentifier as? NSObject).map { Identity(value:$0) },name:title(url))
    }
    static func read(in directory:URL) throws -> [Self] {
        let urls = try FileManager.default.contentsOfDirectory(at:directory,
                                                              includingPropertiesForKeys:Array(keys),
                                                              options:.skipsHiddenFiles)
        return urls.compactMap { try? snapshot($0) }.sorted { $0.date > $1.date }
    }
}
