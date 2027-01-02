import Foundation

// The real filesystem operations, revision checks, and UI reducer are compiled into
// this program. Spatial map I/O is outside these fixture tests and stubbed only here.
nonisolated enum SessionWriter { static func archiveID(at:URL) -> UUID? { nil } }
nonisolated enum Relocalization {
    static func hasWaypoint(_ id:UUID) -> Bool { false }
    static func hasEndpoint(_ id:UUID) -> Bool { false }
    static func removeEndpoint(_ id:UUID) {}
    static func removeWaypoint(_ id:UUID) throws {}
}

@main struct ArchiveDeleteInteractionCheck {
    nonisolated static func main() async throws {
        typealias Model = ArchiveDeleteInteraction<String>
        var m = Model()
        let first = m.begin("A")!
        precondition(m.end(first,id:"A",leading:20_000,cross:0,width:350) == nil)
        precondition(m.phase == .revealed("A"))
        precondition(m.end(first,id:"A",leading:20_000,cross:0,width:350) == nil)
        let stale = m.begin("A")!
        m.arm("A")
        precondition(m.end(stale,id:"A",leading:300,cross:0,width:350) == nil)
        precondition(m.confirm("B") == nil && m.phase == .confirming("A"))
        let switchRow = m.begin("B")!
        precondition(m.end(switchRow,id:"B",leading:215,cross:8,width:350) == nil)
        precondition(m.phase == .revealed("B") && !m.active("A"))
        let cancel = m.begin("B")!
        precondition(m.end(cancel,id:"B",leading:-100,cross:0,width:350) == nil && m.phase == .closed)
        m.reveal("A")
        let v = m.begin("A")!
        precondition(m.end(v,id:"A",leading:110,cross:180,width:350) == nil)
        precondition(m.end(v,id:"A",leading:55,cross:10,width:350) == nil)
        precondition(m.end(v,id:"B",leading:300,cross:0,width:350) == nil)
        m.reset()   // leaving tab, scrolling, reloading, or going inactive
        precondition(m.end(v,id:"A",leading:200,cross:0,width:350) == nil)
        let reveal = m.begin("A")!
        precondition(m.end(reveal,id:"A",leading:205,cross:15,width:350) == nil)
        let follow = m.begin("A")!
        precondition(m.end(follow,id:"A",leading:205,cross:15,width:350) == "A")
        precondition(m.begin("A") == nil && m.end(follow,id:"A",leading:240,cross:0,width:350) == nil)
        m.arm("A")
        precondition(m.phase == .closed && m.confirm("A") == nil)
        m.finish("A"); m.reveal("B"); m.arm("B")
        precondition(m.confirm("B") == "B" && m.confirm("B") == nil)
        m.finish("B")
        m.arm("A")
        precondition(m.end(m.begin("A")!,id:"A",leading:150,cross:0,width:350) == "A")
        m.finish("A")
        precondition(m.inFlight.isEmpty && m.phase == .closed)
        print("PASS first full swipe, same-row second gesture/tap, reverse, vertical/short, cross-row, stale and duplicate events")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("imu430-tests-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let keep=root.appendingPathComponent("keep.json"), remove=root.appendingPathComponent("remove.json")
        let alias=root.appendingPathComponent("alias.json")
        let original=Data([3,5,7,9])
        try original.write(to:keep)
        try Data("sample".utf8).write(to:remove)
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:keep)
        let before = try ArchiveFile.read(in:root)
        precondition(before.count == 2 && before.map(\.size).reduce(0,+)==10)
        let staleFile=before.first { $0.id.lastPathComponent=="remove.json" }!
        try Data("different content".utf8).write(to:remove)
        do {
            try await ArchiveFile.delete(remove,expected:staleFile)
            preconditionFailure("changed archive deleted")
        } catch {
            precondition((error as NSError).domain=="TripLibrary")
        }
        let current=try ArchiveFile.read(in:root).first { $0.id.lastPathComponent=="remove.json" }!
        do {
            try await ArchiveFile.delete(keep,expected:current)
            preconditionFailure("wrong archive deleted")
        } catch {
            precondition((error as NSError).domain=="TripLibrary")
        }
        try await ArchiveFile.delete(current.id,expected:current)
        let remaining=try ArchiveFile.read(in:root)
        let bytes=try Data(contentsOf:keep)
        precondition(remaining.count==1 && remaining[0].id.lastPathComponent=="keep.json" && remaining[0].size==4)
        precondition(bytes==original && !FileManager.default.fileExists(atPath:remove.path))
        print("PASS actual filesystem: mutation and wrong target refused, exact delete, survivor bytes/count/size after reread; symlink excluded")
    }
}
