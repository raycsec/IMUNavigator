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
        let routeID=UUID()
        let samples=PersonalRouteSamples((0..<20).map { .init(id:$0*3,point:SIMD3(Double($0),0,0),gapBefore:$0==10) })
        let goal=PersonalRouteGoal(archive:routeID,samples:samples,index:4)
        let p=SIMD3<Double>(7,0,0)
        precondition(goal.candidatePath(epoch:routeID,recordedID:21,endpoint:false,origin:p) ==
            [SIMD3(4,0,0),SIMD3(5,0,0),SIMD3(6,0,0),p])
        precondition(goal.candidatePath(epoch:routeID,recordedID:nil,endpoint:false,origin:p)==nil)
        precondition(goal.candidatePath(epoch:UUID(),recordedID:21,endpoint:true,origin:p)==nil)
        precondition(goal.candidatePath(epoch:routeID,recordedID:54,endpoint:true,origin:SIMD3(18,0,0))==nil)
        let priorFrame=PersonalRouteGoal(archive:routeID,samples:samples,index:4,rebaseThrough:23)
        precondition(priorFrame.candidatePath(epoch:routeID,recordedID:21,endpoint:false,origin:p) == nil)
        let many=PersonalRouteSamples((0..<12_000).map { .init(id:$0,point:SIMD3(Double($0),0,0),gapBefore:false) })
        let deep=PersonalRouteGoal(archive:routeID,samples:many,index:13).candidatePath(epoch:routeID,recordedID:11_999,
            endpoint:true,origin:SIMD3(11_999,0,0))
        precondition(deep?.first == SIMD3(13,0,0) && deep?.last == SIMD3(11_999,0,0) && (deep?.count ?? 0) <= 2050)
        let forward=PersonalRouteGoal(archive:routeID,samples:samples,index:8)
        precondition(forward.candidatePath(epoch:routeID,recordedID:18,endpoint:false,origin:SIMD3(6,0,0)) ==
            [SIMD3(8,0,0),SIMD3(7,0,0),SIMD3(6,0,0)])
        print("PASS recorded destination: ordinal direction, preexisting matched map required, unknown midpoint, mismatched archive, route gap")
        let route=(0...16).map { SIMD3(Double($0),0.0,0.0) }
        func match(_ points:[SIMD3<Double>],eye:SIMD3<Double>,dest:Int=0,gap:Int?=nil,
                   visual:Bool=true,anchor:Int=3,rebase:Int?=nil,checkpoint:[SIMD3<Double>]?=nil)->PersonalRouteGoal.Placement? {
            let samples=PersonalRouteSamples(points.enumerated().map { .init(id:$0.offset,point:$0.element,gapBefore:gap==$0.offset,visual:visual) })
            return PersonalRouteGoal(archive:routeID,samples:samples,index:dest,rebaseThrough:rebase).placement(epoch:routeID,
                       recordedID:anchor,endpoint:false,origin:points[anchor],point:eye,checkpointPath:checkpoint ?? Array(points.prefix(anchor+1)))
        }
        let eye=SIMD3(8.1,0.22,0),back=match(route,eye:SIMD3(8.1,0.22,0)),forwardLeg=match(route,eye:SIMD3(8.1,0.22,0),dest:15)
        precondition(back?.index==8 && back?.path.first==route[0] && back?.path.last==eye)
        precondition(forwardLeg?.path.first==route[15] && forwardLeg?.path.last==eye)
        precondition(match(route,eye:eye,dest:15,gap:5)==nil && match(route,eye:eye,dest:15,gap:12)==nil)
        precondition(match(route,eye:eye,visual:false)==nil && match(route,eye:SIMD3(8,0,3))==nil)
        precondition(match(route+route.reversed(),eye:eye)==nil)
        precondition(match(route+route.reversed().map { $0+SIMD3(0,0.9,0) },eye:eye)==nil)
        precondition(match(route+[SIMD3(8,-4,0),SIMD3(8,4,0)],eye:eye)==nil)
        precondition(match(route,eye:route[12],dest:1,anchor:12,rebase:7)==nil)
        precondition(match(route,eye:route[12],dest:8,anchor:12,rebase:7)?.path.first==route[8])
        let jump=Array(route.prefix(4))+[SIMD3(103,43,2)]
        precondition(match(jump,eye:route[0],dest:4)==nil && match(jump,eye:route[0],dest:3)?.path.first==route[3])
        var detailed=(0..<4500).map { SIMD3(Double($0)*0.2,0.0,0.0) }
        precondition(match(detailed,eye:detailed[4],dest:4499,anchor:10)?.path.first==detailed.last)
        detailed[2003].y=2.5
        precondition(match(detailed,eye:detailed[4],dest:4499,anchor:10)==nil)
        let east=(0...12).map { SIMD3(Double($0-12),0.0,0.0) },west=east.map { SIMD3(-$0.x,$0.y,$0.z) }
        precondition(match(east,eye:east[12],anchor:12,checkpoint:east) != nil && match(west,eye:west[12],anchor:12,checkpoint:east)==nil)
        let left=[SIMD3<Double>(0,0,0),SIMD3(0,2,0),SIMD3(0,4,0),SIMD3(2,4,0)]
        let right=[SIMD3<Double>(0,0,0),SIMD3(2,0,0),SIMD3(2,2,0),SIMD3(2,4,0)]
        precondition(match(right,eye:right[3],anchor:3,checkpoint:left)==nil)
        let dense=(0...50).map { SIMD3(Double($0)/10,0.0,0.0) }
        let initial=match(dense,eye:SIMD3(2.01,0,0),anchor:30)
        precondition(initial?.index==20 && initial?.stillNearest(at:SIMD3(2.03,0,0))==true && initial?.stillNearest(at:SIMD3(2.30,0,0))==false)
        let renewed=match(dense,eye:SIMD3(2.30,0,0),anchor:30)
        precondition(renewed?.index==23 && renewed?.ending(at:SIMD3(2.31,0,0)).last==SIMD3(2.31,0,0))
        print("PASS synthetic interior return, ordered prefix, ordinal recheck, sparse edges and ambiguous branches")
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
        try JourneyBookmarks.retain(active,id:aliasID,in:folder,slot:1)
        try JourneyBookmarks.retain(active,id:aliasID,in:folder,slot:2)
        precondition(JourneyBookmarks.available(aliasID,in:folder)==[0,1,2])
        try JourneyBookmarks.remove(aliasID,in:folder,slot:1)
        precondition(JourneyBookmarks.available(aliasID,in:folder)==[0,2])
        let final=try Data(contentsOf:active)
        precondition(final==body)
        // Combined count/bytes gate recognizes all slot names, including legacy UUID.plist.
        try JourneyBookmarks.retain(active,id:other,in:folder,maxBytes:4096,maxCount:1,slot:2)
        precondition(JourneyBookmarks.available(aliasID,in:folder).isEmpty && JourneyBookmarks.available(other,in:folder)==[2])
        print("PASS three slots: per-item removal preserves source, combined legacy/new capacity")
        print("PASS journey archive: hard-link identity, old data after atomic replacement, capacity, rollback, pruning and deletion")
    }
}
