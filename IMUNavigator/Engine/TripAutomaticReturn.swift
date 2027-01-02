import Foundation

/// Map files are search candidates, never fixes. Keep the first pose only
/// for comparison; reinstall the winning world and verify again before use.
nonisolated enum TripAutomaticReturn {
    enum Map:Equatable,Sendable { case endpoint,waypoint(Int) }
    enum Display:Equatable { case waiting,found,notFound }
    static func maps(endpoint:Bool,slots:[Int],preferred:Map? = nil)->[Map] {
        var list:[Map]=endpoint ? [.endpoint] : []
        for n in 0..<3 where slots.contains(n) { list.append(.waypoint(n)) }
        if let preferred,let i=list.firstIndex(of:preferred) { list.remove(at:i);list.insert(preferred,at:0) }
        return list
    }
    struct Search {
        enum Step:Equatable { case scan(Map),accept,unavailable }
        let maps:[Map]
        private var cursor=0,verifying=false,done=false
        private var winner:(map:Map,point:SIMD3<Double>,index:Int)?
        init(_ maps:[Map]) { self.maps=maps }
        var current:Map? { done ? nil : verifying ? winner?.map : maps.indices.contains(cursor) ? maps[cursor] : nil }
        var progress:(number:Int,total:Int,verifying:Bool)? {
            current==nil ? nil : (verifying ? maps.count : cursor+1,maps.count,verifying)
        }
        mutating func finish(point:SIMD3<Double>? = nil,index:Int? = nil)->Step {
            guard let map=current else { done=true;return .unavailable }
            if let point,let index,index>=0,point.x.isFinite,point.y.isFinite,point.z.isFinite {
                if let winner {
                    let d=point-winner.point
                    guard hypot(hypot(d.x,d.y),d.z)<=0.80,index==winner.index else { done=true;return .unavailable }
                } else { winner=(map,point,index) }
                if verifying || maps.count==1 { done=true;return .accept }
            }
            if verifying { done=true;return .unavailable }
            cursor+=1
            if cursor<maps.count { return .scan(maps[cursor]) }
            guard let winner else { done=true;return .unavailable }
            verifying=true;return .scan(winner.map)
        }
    }
    static func onLeg(_ p:SIMD3<Double>,from a:SIMD3<Double>,to b:SIMD3<Double>)->Bool {
        let e=b-a,v=p-a,n=e.x*e.x+e.y*e.y+e.z*e.z,dot=v.x*e.x+v.y*e.y+v.z*e.z
        guard n.isFinite,dot.isFinite else { return false }
        let t=n>0 ? max(0,min(1,dot/n)) : 0,d=v-e*t
        return hypot(d.x,d.y)<=1.25 && abs(d.z)<=0.70
    }
    static func freshMap(now:Double,frame:Double,foreground:Bool,camera:Bool,walkingAllowed:Bool)->Bool {
        foreground && camera && walkingAllowed && frame>=0 && now>=frame && now-frame<0.30
    }
    static func display(request:UUID?,accepted:UUID?,returning:Bool,fresh:Bool,searching:Bool)->Display? {
        guard let request else { return nil }
        if searching { return accepted==nil ? .waiting : .notFound }
        return request==accepted && returning && fresh ? .found : .notFound
    }
}

nonisolated struct HistorySceneSupport:Sendable {
    typealias P=SIMD3<Float>
    private typealias Cell=SIMD3<Int32>
    private var cells=Set<Cell>(),neighborhoods=Set<Cell>(),savedIDs=Set<UInt64>()
    private static func cell(_ p:P,scale:Float)->Cell? {
        guard abs(p.x)<100_000,abs(p.y)<100_000,abs(p.z)<100_000 else { return nil }
        return Cell(Int32(floor(p.x*scale)),Int32(floor(p.y*scale)),Int32(floor(p.z*scale)))
    }
    init(_ points:[P],identifiers:[UInt64]) {
        // No sampling of the archive: omitted points must never vote as novel.
        guard points.count<=100_000,points.count==identifiers.count else { return }
        savedIDs=Set(identifiers)
        guard savedIDs.count==points.count else { return }
        for p in points {
            guard let fine=Self.cell(p,scale:6),let coarse=Self.cell(p,scale:3) else { cells=[];neighborhoods=[];return }
            cells.insert(fine);neighborhoods.insert(coarse)
        }
    }
    /// Use a lower bound to ALL occupied boxes, not voxel centers. A point
    /// one micrometre across a face, edge or corner must not count as novel.
    private func awayFromArchive(_ p:P)->Bool {
        guard let base=Self.cell(p,scale:3) else { return false }
        for dx:Int32 in -1...1 { for dy:Int32 in -1...1 { for dz:Int32 in -1...1 {
            let c=Cell(base.x+dx,base.y+dy,base.z+dz)
            guard neighborhoods.contains(c) else { continue }
            let low=P(Float(c.x),Float(c.y),Float(c.z))/3,high=P(Float(c.x+1),Float(c.y+1),Float(c.z+1))/3
            let x=max(0,low.x-p.x,p.x-high.x),y=max(0,low.y-p.y,p.y-high.y),z=max(0,low.z-p.z,p.z-high.z)
            if x*x+y*y+z*z<=0.27*0.27 { return false }
        } } }
        return true
    }
    func supports(_ points:[P],identifiers:[UInt64],eye:P,right:P,up:P,forward:P)->Bool {
        guard !cells.isEmpty,points.count==identifiers.count else { return false }
        func dot(_ a:P,_ b:P)->Float { a.x*b.x+a.y*b.y+a.z*b.z }
        var seen=Set<Cell>(),novel=[P](),novelIDs=Set<UInt64>()
        var xmin=Float.infinity,xmax = -Float.infinity,ymin=Float.infinity,ymax = -Float.infinity
        for i in stride(from:0,to:points.count,by:max(1,(points.count+511)/512)) {
            let p=points[i],d=p-eye,z=dot(d,forward),x=dot(d,right),y=dot(d,up)
            guard z>=0.25,z<=5,abs(x)<0.85*z,abs(y)<0.85*z,let c=Self.cell(p,scale:6) else { continue }
            if cells.contains(c) {
                if seen.insert(c).inserted { xmin=min(xmin,x);xmax=max(xmax,x);ymin=min(ymin,y);ymax=max(ymax,y) }
            } else if novel.count<6,!savedIDs.contains(identifiers[i]),!novelIDs.contains(identifiers[i]),
                      awayFromArchive(p),novel.allSatisfy({ dot(p-$0,p-$0)>=0.20*0.20 }) {
                novel.append(p);novelIDs.insert(identifiers[i])
            }
            if seen.count>=12,novel.count>=6,xmax-xmin>=0.8,ymax-ymin>=0.45 { return true }
        }
        return false
    }
    /// Live luma can reject a covered lens, not identify the site. No pixel
    /// or descriptor is retained.
    static func textured(width:Int,height:Int,luma:(Int,Int)->UInt8)->Bool {
        guard width>=80,height>=64 else { return false }
        let dx=max(2,width/160),dy=max(2,height/160);var patches=0
        for j in 1...7 { for i in 1...9 {
            let x=width*i/10,y=height*j/8
            let a=Int(luma(x-dx,y)),b=Int(luma(x+dx,y)),c=Int(luma(x,y-dy)),d=Int(luma(x,y+dy))
            if max(a,b,c,d)-min(a,b,c,d)>=12 { patches+=1 }
        } }
        return patches>=8
    }
}
