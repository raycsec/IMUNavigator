import Foundation

/// A small overlay of original records, independent of spatial/ordinal thinning.
/// Never infer a stop from legacy numeric zeros. Durable trip data is untouched.
nonisolated struct TripSpeedTransitions<Sample> {
    enum State { case unknown, moving, knownZero }
    private let limit: Int
    private var edges = [(Int,Sample)]()
    private var previous: (id:Int,state:State,point:Sample)?
    private var lastID:Int?
    private var ordered=true
    init(limit:Int=256) { self.limit=max(2,limit) }

    mutating func observe(_ point:Sample, id:Int, available:Bool?, speed:Double) {
        if let lastID,id<=lastID { ordered=false; edges.removeAll(); previous=nil }
        lastID=id
        guard ordered, let available else { previous=nil;return }
        let state: State = !available || !speed.isFinite || speed<0 ? .unknown : speed==0 ? .knownZero : .moving
        if let p=previous,p.state != state {
            if edges.last?.0 != p.id { edges.append((p.id,p.point)) }
            edges.append((id,point))
            if edges.count>limit { edges.removeFirst(edges.count-limit) }
        }
        previous=(id,state,point)
    }

    /// Preserve both observations around each retained transition even at the
    /// same physical location. A corrupt/unordered source never gets reordered.
    func including(_ base:[Sample], id:(Sample)->Int)->[Sample] {
        guard ordered,!edges.isEmpty,zip(base,base.dropFirst()).allSatisfy({ id($0.0)<id($0.1) }) else { return base }
        var result=[Sample]();result.reserveCapacity(base.count+edges.count)
        var i=0,j=0
        while i<base.count || j<edges.count {
            if j==edges.count || (i<base.count && id(base[i])<edges[j].0) { result.append(base[i]);i+=1 }
            else if i==base.count || edges[j].0<id(base[i]) { result.append(edges[j].1);j+=1 }
            else { result.append(base[i]);i+=1;j+=1 }
        }
        return result
    }
}
