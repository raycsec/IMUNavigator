import Foundation
import simd

struct RouteRecovery {
    private var path = [Vector]()
    private var previous: Vector?
    private var passed: Vector?
    private var remaining = 0.0
    private(set) var distanceLeft = 0.0
    private(set) var target: Vector?
    // Independent from the next turn/look-ahead waypoint.
    var destination: Vector? { path.first }
    var activeSegment:(from:Vector,to:Vector)? {
        guard let next=path.last else { return nil }
        return (passed ?? next,next)
    }

    static func manualPath(_ original: [Vector], facing degrees: Double) -> [Vector]? {
        guard original.count>=2, let end = original.last,
              degrees.isFinite, (0...360).contains(degrees) else { return nil }
        var reverse = [Vector.zero]
        reverse.reserveCapacity(min(original.count,3072))
        for i in original.indices.dropLast().reversed() {
            let p = original[i]-end
            guard length_squared(p).isFinite else { return nil }
            if length_squared(p-reverse[reverse.count-1]) >= 0.08*0.08 {
                reverse.append(p)
            } else if i==0 && reverse.count>1 {
                reverse[reverse.count-1] = p
            }
        }

        // Estimate the return tangent only up to the first bend or vertical transition.
        var anchor = Vector.zero
        var axis = Vector.zero
        var reach = 0.0
        for p in reverse.dropFirst() {
            let delta = p-anchor
            let travel = hypot(delta.x,delta.y)
            guard abs(delta.z) <= max(0.08,1.5*travel) else { break }
            let radius = hypot(p.x,p.y)
            if reach==0 {
                guard radius>=0.05 else { break }
            } else {
                guard travel>0 else { continue }
                let along = dot(delta,axis)
                if travel<0.16 && along<0.75*travel { continue }
                guard along>=0.75*travel, radius>reach else { break }
            }
            anchor = p
            axis = Vector(p.x/radius,p.y/radius,0)
            reach = radius
            if reach>=2 { break }
        }
        guard reach>=0.9 else { return nil }

        let heading = degrees * .pi/180
        let x = sin(heading), y = cos(heading)
        let c = axis.x*x+axis.y*y
        let s = axis.x*y-axis.y*x
        if reverse.count>3072 {
            let tail = reduce(Array(reverse.dropFirst(32)),limit:3040) { $0 }
            reverse.replaceSubrange(32...,with:tail)
        }
        return reverse.reversed().map { p in
            Vector(p.x*c-p.y*s,p.x*s+p.y*c,p.z)
        }
    }

    static func bounded(_ source: [Vector], end: Vector, limit: Int = 3072) -> [Vector] {
        guard limit>=2, !source.isEmpty else { return [end] }
        var points = reduce(source,limit:limit-1) { $0 }
        if let last = points.last, length(end-last)<0.03 { points[points.count-1] = end }
        else { points.append(end) }
        return points
    }

    static func reduce<T>(_ source: [T], limit: Int, vector: (T) -> Vector) -> [T] {
        guard limit>1 else { return Array(source.prefix(max(0,limit))) }
        guard source.count>limit else { return source }
        let slots = limit-2
        var result = [source[0]]
        result.reserveCapacity(limit)
        func edge(_ i: Int) -> Int { 1+i*(source.count-2)/max(1,slots) }
        var previous = vector(source[0])
        for slot in 0..<slots {
            let lower = edge(slot), upper = edge(slot+1)
            let end = min(source.count,edge(slot+2))
            var mean = Vector.zero
            for i in upper..<end { mean += vector(source[i]) }
            mean /= Double(end-upper)
            let span = mean-previous
            var pick = lower
            var best = -Double.infinity
            for i in lower..<upper {
                let d = vector(source[i])-previous
                let weight = length_squared(cross(span,d))+1e-10*length_squared(d)
                if weight>best { best = weight; pick = i }
            }
            previous = vector(source[pick])
            result.append(source[pick])
        }
        result.append(source[source.count-1])
        return result
    }

    mutating func begin(_ positions: [Vector]) {
        path = positions
        previous = nil
        passed = nil
        target = path.last
        remaining = zip(path,path.dropFirst()).reduce(0.0) { $0+length($1.1-$1.0) }
        distanceLeft = remaining
    }

    mutating func rebase(_ transform: (Vector) -> Vector) {
        path = path.map(transform)
        target = target.map(transform)
        previous = previous.map(transform)
        passed = passed.map(transform)
    }

    private func follows(_ delta: Vector, to next: Vector, at position: Vector) -> Bool {
        guard path.count>1, let passed else { return false }
        let segment = next-passed
        let offset = position-next
        let n = hypot(segment.x,segment.y)
        let travel = hypot(delta.x,delta.y)
        guard n>0.001, abs(segment.z)<0.6*n, abs(offset.z)<0.75, travel>0.008, travel<3 else { return false }
        let axis = Vector(segment.x/n,segment.y/n,0)
        let along = dot(offset,axis)
        return along>=0 && along<2.5 && dot(delta,axis)>0.55*travel &&
               length_squared(offset-axis*along)<1.6*1.6
    }

    mutating func advance(to position: Vector) {
        guard length(position).isFinite else { return }
        let start = previous ?? position
        let line = position-start
        let squared = length_squared(line)
        previous = position
        var projected = 0.0
        while let next = path.last {
            var closest = position
            if squared>0.0001 && squared<9 {
                let t = max(0,min(1,dot(next-start,line)/squared))
                closest = start+line*t
            }
            if length_squared(next-closest)>=0.85*0.85 {
                guard follows(line,to:next,at:position), let from = passed else { break }
                projected += length(next-from)
                if projected>3.5 { break }
            }
            passed = next
            path.removeLast()
            if let following = path.last { remaining = max(0,remaining-length(following-next)) }
        }
        target = path.last
        guard let immediate = path.last else { distanceLeft = 0; return }
        let first = immediate-position
        distanceLeft = remaining+length(first)
        guard length(first)<2.5 else { return }
        let tangent = immediate-(passed ?? position)
        let direction = length_squared(tangent)>1e-6 ? normalize(tangent) : normalize(first)
        var distance = length(first)
        var last = immediate
        for p in path.dropLast().reversed().prefix(48) {
            distance += length(p-last)
            let offset = p-immediate
            let along = dot(offset,direction)
            guard distance<=3.5, along>0, abs(p.z-immediate.z)<1.1,
                  length(offset-direction*along)<0.65 else { break }
            target = p
            last = p
        }
    }
}

struct RouteLock {
    private var gate = LockGate()

    static func nearEndpoint(camera:Vector,anchor:Vector) -> Bool {
        let v = camera-anchor
        return hypot(v.x,v.y)<=2.5 && abs(v.z)<=1.4
    }

    mutating func resolve(expected: String, observed: String?, time: Double, launched: Double,
                          normal: Bool, origin: Vector, camera: Vector, anchor: Vector,
                          endpoint:Bool = false,mapped:Bool = true,age:Double = 0,
                          rotationSpeed:Double = 0,features:Int = .max) -> Vector? {
        guard normal,!expected.isEmpty,expected==observed,time>=launched,time<=launched+18,
              mapped,age>=0,age<0.25,rotationSpeed>=0,rotationSpeed<1.6,features>=20,
              !endpoint || Self.nearEndpoint(camera:camera,anchor:anchor),
              length(origin).isFinite,length(camera).isFinite,length(anchor).isFinite else {
            gate = LockGate()
            return nil
        }
        let delta = camera-anchor
        guard gate.accept(delta,time:time) else { return nil }
        return origin+delta
    }
}

struct LocalTimeline {
    private var points = [(Double,Vector)]()

    mutating func sample(_ position: Vector, at time: Double) {
        if let last = points.last {
            if time<last.0 || time-last.0>0.2 { points.removeAll(keepingCapacity:true) }
            else if time-last.0<0.04 { return }
        }
        points.append((time,position))
        if points.count>90 { points.removeFirst(16) }
    }

    func location(at time: Double) -> Vector? {
        guard let first = points.first,let last = points.last,time>=first.0,time<=last.0+0.05 else { return nil }
        guard let index = points.firstIndex(where:{ $0.0>time }) else { return last.1 }
        let a = points[index-1]
        let b = points[index]
        return a.1+(b.1-a.1)*((time-a.0)/(b.0-a.0))
    }
}
