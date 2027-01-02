import Foundation

struct PersonalRouteSamples: Sendable {
    typealias Sample = PersonalRouteGoal.Sample
    typealias Visitor = (_ ordinal:Int,_ point:Sample) -> Void
    typealias Reader = @Sendable (Range<Int>, Visitor) -> Bool
    let count:Int
    private let reader:Reader
    nonisolated init(count:Int,reader:@escaping Reader) { self.count=count; self.reader=reader }
    nonisolated init(_ values:[Sample]) {
        count=values.count
        reader={ range, visit in
            for i in range { visit(i,values[i]) }
            return true
        }
    }
    nonisolated var indices: Range<Int> { 0..<count }
    nonisolated var isEmpty: Bool { count==0 }
    nonisolated func visit(_ range:Range<Int>,_ f:Visitor)->Bool {
        guard range.lowerBound>=0,range.upperBound<=count else { return false }
        return reader(range,f)
    }
    nonisolated func sample(_ i:Int)->Sample? {
        guard indices.contains(i) else { return nil }
        var result:Sample?
        return visit(i..<(i+1),{ _,p in result=p }) ? result : nil
    }
    /// Archive ordinals are one-based in the UI. A legacy waypoint without a
    /// recorded sample ID has no ordinal; never substitute the origin or start.
    nonisolated func originalOrdinal(forConfirmedID id:Int?) -> Int? {
        guard let id, let i=index(forID:id) else { return nil }
        return i+1
    }
    nonisolated func index(forID wanted:Int) -> Int? {
        var lo=0,hi=count
        while lo<hi {
            let mid=lo+(hi-lo)/2
            guard let p=sample(mid) else { return nil }
            if p.id<wanted { lo=mid+1 } else { hi=mid }
        }
        guard let found=sample(lo),found.id==wanted else { return nil }
        if lo+1<count {
            guard let next=sample(lo+1),next.id>wanted else { return nil }
        }
        return lo
    }

}

/// Selected historical destination, NOT a current device fix.
struct PersonalRouteGoal: Sendable {
    struct Sample: Sendable {
        let id: Int
        let point: SIMD3<Double>
        let gapBefore: Bool
        var visual:Bool=true
    }
    let archive: UUID
    let samples: PersonalRouteSamples
    let index: Int
    var rebaseThrough:Int? = nil

    private nonisolated func seam(_ a:Sample,_ b:Sample)->Bool {
        b.gapBefore || (rebaseThrough.map { a.id <= $0 && b.id > $0 } ?? false)
    }
    private nonisolated func continuous(_ a:Sample,_ b:Sample)->Bool {
        let d=b.point-a.point
        return b.id>a.id && !seam(a,b) && d.x*d.x+d.y*d.y+d.z*d.z<=16
    }

    /// Prepare display geometry on a utility queue. Never activate it unless
    /// the existing ARKit relocalization gate subsequently confirms this map.
    nonisolated func candidatePath(epoch: UUID, recordedID: Int?, endpoint: Bool,
                                   origin: SIMD3<Double>) -> [SIMD3<Double>]? {
        guard epoch == archive, samples.indices.contains(index),
              origin.x.isFinite,origin.y.isFinite,origin.z.isFinite else { return nil }
        let start:Int
        if let wanted = recordedID {
            // IDs are ordered in the app's archive; never snap to nearby geometry.
            guard let bound=samples.index(forID:wanted) else { return nil }
            if let rebaseThrough,wanted<=rebaseThrough { return nil } // saved in an older route frame
            start=bound
        } else if endpoint,!samples.isEmpty {
            start=samples.count-1 // old endpoint only; never infer midpoint correspondence
        } else { return nil }
        guard let bound=samples.sample(start) else { return nil }
        let anchor=bound.point-origin
        guard hypot(hypot(anchor.x,anchor.y),anchor.z)<=2.5 else { return nil }
        let a=min(index,start), b=max(index,start)
        // Validate every recorded sample/gap but put a bounded polyline on screen.
        let stride=max(1,(b-a+2046)/2047)
        var path=[SIMD3<Double>](), valid=true, previous:Sample?
        guard samples.visit(a..<(b+1),{ i,p in
            if !p.point.x.isFinite || !p.point.y.isFinite || !p.point.z.isFinite ||
                (previous.map { !continuous($0,p) } ?? false) { valid=false }
            previous=p
            if (i-a)%stride==0 || i==b { path.append(p.point) }
        }), valid,!path.isEmpty else { return nil }
        if index>start { path.reverse() }
        if path.last != origin { path.append(origin) }
        return path
    }
}

extension PersonalRouteGoal {
    typealias P=SIMD3<Double>
    struct Placement:Sendable {
        let index:Int,point:P,leg:[P],neighbors:[(index:Int,point:P)]
        nonisolated func ending(at final:P)->[P] { leg.last==final ? leg : leg+[final] }
        nonisolated var path:[P] { ending(at:point) }
        nonisolated func stillNearest(at final:P)->Bool {
            guard PersonalRouteGoal.square(final-point)<=0.35*0.35 else { return false }
            var best=Double.infinity,nearest:Int?
            for p in neighbors {
                let d=PersonalRouteGoal.square(final-p.point)
                if d<best { nearest=p.index;best=d }
            }
            return nearest==index && best<=1
        }
    }
    private nonisolated static func dot(_ a:P,_ b:P)->Double { a.x*b.x+a.y*b.y+a.z*b.z }
    private nonisolated static func square(_ p:P)->Double { dot(p,p) }

    /// Secure place evidence is not sufficient if the route file does not
    /// agree with the checkpoint's ordered capture prefix. Compare BOTH
    /// ways at normalized arc length, including every vertex of each path.
    private nonisolated func agreesWithCheckpoint(_ saved:[P],anchor:Int)->Bool {
        func norm(_ p:P)->Double { hypot(hypot(p.x,p.y),p.z) }
        guard (2...3072).contains(saved.count),anchor>0,let start=samples.sample(0),
              norm(start.point-saved[0])<=1 else { return false }
        var arc=[0.0]
        for j in 1..<saved.count {
            let d=norm(saved[j]-saved[j-1])
            guard d.isFinite else { return false }
            arc.append(arc[j-1]+d)
        }
        let stored=arc[arc.count-1]
        guard stored.isFinite,stored>=1,saved.contains(where:{ norm($0-saved[0])>=1 }) else { return false }
        var previous=start.point,total=0.0
        guard samples.visit(0..<(anchor+1),{ _,p in total+=norm(previous-p.point);previous=p.point }),
              total.isFinite,total>=1,abs(total-stored)<=min(8,max(1.5,stored*0.06)) else { return false }
        var travelled=0.0,j=1,k=0,valid=true
        previous=start.point
        guard samples.visit(0..<(anchor+1),{ i,p in
            guard valid else { return }
            let length=norm(p.point-previous),next=travelled+length
            let mapped=i==anchor ? stored : min(stored,next/total*stored)
            while j<arc.count-1 && arc[j]<mapped { j+=1 }
            let span=arc[j]-arc[j-1],f=span>0 ? max(0,min(1,(mapped-arc[j-1])/span)) : 0
            if norm(p.point-(saved[j-1]+f*(saved[j]-saved[j-1])))>1 { valid=false;return }
            while k<arc.count && arc[k]<=mapped {
                let u=length>0 ? max(0,min(1,(arc[k]/stored*total-travelled)/length)) : 0
                if norm(saved[k]-(previous+u*(p.point-previous)))>1 { valid=false;return }
                k+=1
            }
            travelled=next;previous=p.point
        }) else { return false }
        return valid && k==arc.count
    }

    /// Worker queue only, after independent ARKit registration. Original
    /// sample order, not the point nearest a simplified preview, identifies
    /// a possible visit; a second visit or unverifiable chord rejects it.
    nonisolated func placement(epoch:UUID,recordedID:Int?,endpoint:Bool,origin:P,point:P,checkpointPath:[P])->Placement? {
        guard epoch==archive,samples.indices.contains(index),Self.square(origin).isFinite,Self.square(point).isFinite else { return nil }
        let anchor:Int
        if let id=recordedID,let i=samples.index(forID:id) {
            guard rebaseThrough.map({id > $0}) ?? true else { return nil }
            anchor=i
        } else if recordedID==nil,endpoint,rebaseThrough==nil,Self.square(point-origin)<=1 { anchor=samples.count-1 }
        else { return nil }
        guard let fixed=samples.sample(anchor),Self.square(fixed.point-origin)<=2.5*2.5,
              checkpointPath.last==origin,agreesWithCheckpoint(checkpointPath,anchor:anchor) else { return nil }
        let radius=1.8+0.35
        var previous:Sample?,lastHit:Int?,first:P?,last:P?,run=0.0
        var neighbors=[(index:Int,point:P)](),unique=Set<P>()
        var nearest:Int?,best=Double.infinity,valid=true,expected=0
        guard samples.visit(samples.indices,{ i,p in
            guard valid else { return }
            guard i==expected,Self.square(p.point).isFinite,previous.map({p.id > $0.id}) ?? true else { valid=false;return }
            expected+=1
            let d=Self.square(p.point-point)
            if p.visual && d<best { best=d;nearest=i }
            if p.visual,d<=1.36*1.36,unique.insert(p.point).inserted {
                guard neighbors.count<512 else { valid=false;return }
                neighbors.append((i,p.point))
            }
            let broken=previous.map { seam($0,p) } ?? false
            var near=d<=radius*radius
            if let previous,!broken {
                let delta=p.point-previous.point,n=Self.square(delta)
                if n>0 {
                    let t=max(0,min(1,Self.dot(point-previous.point,delta)/n))
                    if Self.square(point-(previous.point+t*delta))<=radius*radius {
                        guard n<=16 else { valid=false;return }
                        near=true
                        let length=sqrt(n),axis=delta/length,mid=Self.dot(point-previous.point,axis)
                        let half=sqrt(max(0,radius*radius-Self.square(previous.point+mid*axis-point)))
                        let a=max(0,mid-half),b=min(length,mid+half)
                        if b>=a {
                            if first==nil { first=previous.point+a*axis }
                            last=previous.point+b*axis;run+=b-a
                        }
                    }
                }
            }
            if near {
                if let h=lastHit,i>h+1 || broken { valid=false;return }
                lastHit=i
            }
            previous=p
        }),valid,expected==samples.count,let nearest,best<=1,lastHit != nil else { return nil }
        if let first,let last,run-sqrt(Self.square(last-first))>1.1 { return nil }
        let a=min(nearest,min(index,anchor)),b=max(nearest,max(index,anchor)),lo=min(nearest,index),hi=max(nearest,index)
        let step=max(1,(hi-lo+2046)/2047)
        var path=[P](),prior:Sample?
        guard samples.visit(a..<(b+1),{ i,p in
            if let prior,!continuous(prior,p) { valid=false }
            prior=p
            if (lo...hi).contains(i), (i-lo)%step==0 || i==hi { path.append(p.point) }
        }),valid,!path.isEmpty else { return nil }
        if step>1 {
            var lastT=0.0
            guard samples.visit(lo..<(hi+1),{ i,p in
                guard valid,i<hi else { return }
                let k=(i-lo)/step
                if (i-lo)%step==0 { lastT=0 }
                let start=path[k],delta=path[k+1]-start,n=Self.square(delta)
                let t=n>0 ? max(0,min(1,Self.dot(p.point-start,delta)/n)) : 0
                if Self.square(p.point-(start+t*delta))>0.40*0.40 || (lastT-t)*sqrt(n)>0.4 { valid=false }
                lastT=max(lastT,t)
            }),valid else { return nil }
        }
        if index>nearest { path.reverse() }
        return Placement(index:nearest,point:point,leg:path,neighbors:neighbors)
    }
}
