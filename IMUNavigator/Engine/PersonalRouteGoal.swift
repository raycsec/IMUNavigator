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
    }
    let archive: UUID
    let samples: PersonalRouteSamples
    let index: Int
    var rebaseThrough:Int? = nil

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
        var path=[SIMD3<Double>](), valid=true, previous:Int?
        guard samples.visit(a..<(b+1),{ i,p in
            if !p.point.x.isFinite || !p.point.y.isFinite || !p.point.z.isFinite ||
                (i>a && (p.gapBefore || p.id <= (previous ?? p.id))) { valid=false }
            previous=p.id
            if (i-a)%stride==0 || i==b { path.append(p.point) }
        }), valid,!path.isEmpty else { return nil }
        if index>start { path.reverse() }
        if path.last != origin { path.append(origin) }
        return path
    }
}
