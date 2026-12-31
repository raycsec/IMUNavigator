import Foundation

@main struct JourneyBookmarksCheck {
    static func main() throws {
        typealias D = DepthDisplayPolicy
        func view(_ age: Double = 0.02, _ normal: Bool = true, _ motion: Bool = false,
                  _ passenger: Bool = false, _ rapid: Bool = false, _ pose: Bool = true) -> D.Mode {
            D.select(age:age,normal:normal,motionLimited:motion,passenger:passenger,rapid:rapid,validPose:pose)
        }
        precondition(view() == .registered && view(0.02,true,false,true) == .currentFrame)
        precondition(view(0.02,false,true,false,false,false) == .currentFrame)
        precondition(view(0.02,true,false,false,true) == .currentFrame)
        precondition(view(.nan) == .hidden && view(-0.02) == .hidden && view(0.31) == .hidden)
        precondition(view(0.01,false,false,true) == .hidden && view(0.01,true,false,false,false,false) == .hidden)
        print("PASS depth presentation: stale/future/unavailable rejected; motion-limited/passenger single frame only")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("journey-test-" + UUID().uuidString)
        let folder = root.appendingPathComponent("waypoints")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let active = root.appendingPathComponent("current")
        let id = UUID(), other = UUID()
        let body = Data(repeating:42,count:4096)
        try body.write(to:active,options:.atomic)
        try JourneyBookmarks.retain(active,id:id,in:folder,maxBytes:8192,maxCount:2)
        let archive = JourneyBookmarks.url(id,in:folder)
        func inode(_ url: URL) throws -> NSNumber? {
            try fm.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber
        }
        let first = try inode(active), second = try inode(archive)
        precondition(first != nil && first == second)
        let next = Data(repeating:77,count:3072)
        try next.write(to:active,options:.atomic)
        let oldBytes = try Data(contentsOf:archive)
        precondition(oldBytes == body)
        try JourneyBookmarks.retain(active,id:other,in:folder,maxBytes:8192,maxCount:2)
        let oversize = root.appendingPathComponent("oversize")
        try Data(repeating:0,count:8193).write(to:oversize)
        do { try JourneyBookmarks.retain(oversize,id:id,in:folder,maxBytes:8192,maxCount:2); preconditionFailure("accepted oversize") }
        catch let error as CocoaError { precondition(error.code == .fileWriteOutOfSpace) }
        let stillOld = try Data(contentsOf:archive)
        precondition(stillOld == body)
        try JourneyBookmarks.retain(active,id:id,in:folder,maxBytes:4096,maxCount:1)
        precondition(!JourneyBookmarks.contains(other,in:folder) && JourneyBookmarks.contains(id,in:folder))
        let linked = try Data(contentsOf:archive)
        precondition(linked == next)
        try JourneyBookmarks.remove(id,in:folder)
        try JourneyBookmarks.remove(id,in:folder)
        let source = try Data(contentsOf:active)
        let remaining = try fm.contentsOfDirectory(atPath:folder.path)
        precondition(source == next && remaining.isEmpty)
        // Removing the current reference alone must not silently delete a trip's shared map.
        let linkID = UUID()
        try body.write(to:active,options:.atomic)
        try JourneyBookmarks.retain(active,id:linkID,in:folder)
        try fm.removeItem(at:active)
        precondition(JourneyBookmarks.contains(linkID,in:folder))
        let retained = try Data(contentsOf:JourneyBookmarks.url(linkID,in:folder))
        precondition(retained == body)
        try JourneyBookmarks.remove(linkID,in:folder)
        precondition(!JourneyBookmarks.contains(linkID,in:folder))
        // Alias the parent, not the app-controlled archive directory itself,
        // exactly as /var resolves to /private/var on Apple.
        let aliasRoot = root.appendingPathComponent("root-alias")
        try fm.createSymbolicLink(at:aliasRoot,withDestinationURL:root)
        let aliasedFolder = aliasRoot.appendingPathComponent("waypoints",isDirectory:true)
        try body.write(to:active,options:.atomic)
        let aliasID = UUID()
        try JourneyBookmarks.retain(active,id:aliasID,in:aliasedFolder,maxBytes:4096,maxCount:1)
        let aliasContents = try Data(contentsOf:JourneyBookmarks.url(aliasID,in:folder))
        precondition(aliasContents == body)
        try JourneyBookmarks.remove(aliasID,in:aliasedFolder)
        try JourneyBookmarks.remove(aliasID,in:aliasedFolder)
        let unsafeLeaf = root.appendingPathComponent("archive-link")
        try fm.createSymbolicLink(at:unsafeLeaf,withDestinationURL:folder)
        do { try JourneyBookmarks.retain(active,id:aliasID,in:unsafeLeaf); preconditionFailure("followed archive symlink") }
        catch let error as CocoaError { precondition(error.code == .fileWriteNoPermission) }
        precondition(!JourneyBookmarks.contains(aliasID,in:folder))
        try JourneyBookmarks.retain(active,id:aliasID,in:folder)
        precondition(!JourneyBookmarks.contains(aliasID,in:unsafeLeaf))
        do { try JourneyBookmarks.remove(aliasID,in:unsafeLeaf); preconditionFailure("deleted via symlink") }
        catch let error as CocoaError { precondition(error.code == .fileWriteNoPermission) }
        precondition(JourneyBookmarks.contains(aliasID,in:folder))
        print("PASS journey archive: hard-link identity, old data after atomic replacement, capacity, rollback, pruning and deletion")
    }
}
