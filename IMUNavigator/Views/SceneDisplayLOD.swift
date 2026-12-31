import Foundation
import simd

/// Screen-space representatives for a particular view. Does not touch the
/// session store. At a camera change only tile bounds and a bounded set of
/// candidates are consulted; offscreen blocks' point arrays are not visited.
nonisolated enum SceneDisplayLOD {
    struct Result {
        var indices=[Int]()
        var visibleTiles=0
        var visitedPoints=0
    }
    static func select(_ cloud:CloudSnapshot, center:SIMD3<Double>, scale:Double,
                       view:OrbitViewport, limit:Int) -> Result {
        var result=Result()
        guard view.width>0, view.height>0, scale.isFinite, scale>0, limit>0 else { return result }
        let budget=min(limit,Int(UInt16.max),max(1,view.width*view.height/9))
        let origin=SIMD3<Float>(center), s=Float(scale)
        func scene(_ p:SIMD3<Float>) -> SIMD3<Float> {
            let q=(p-origin)*s
            return SIMD3(q.x,q.z,-q.y)
        }
        let columns=min(view.width,budget,max(1,Int(sqrt(Float(budget)*Float(view.width)/Float(view.height)))))
        let rows=min(view.height,max(1,budget/columns))
        let pitchX=Float(view.width)/Float(columns), pitchY=Float(view.height)/Float(rows)
        let pitch=min(pitchX,pitchY)
        var tiles=[(Range<Int>,Int)](), weight=0
        tiles.reserveCapacity(cloud.tiles.count)
        for tile in cloud.tiles {
            let ext=(tile.hi-tile.lo)*0.5
            let r=length(ext)*s
            let mid=view.local(scene(tile.lo+ext))
            guard mid.z+r>=OrbitViewport.near, mid.z-r<=OrbitViewport.far,
                  abs(mid.x)-mid.z*view.tanX<=r*sqrt(1+view.tanX*view.tanX),
                  abs(mid.y)-mid.z*view.tanY<=r*sqrt(1+view.tanY*view.tanY) else { continue }
            let depth=max(OrbitViewport.near,mid.z-r)
            let diameter=r/depth*Float(view.height)/view.tanY
            let n = min(tile.range.count,Int(min(Float(tile.range.count),max(2,pow(diameter/pitch+1,2)*2))))
            tiles.append((tile.range,n)); weight+=n
        }
        result.visibleTiles=tiles.count
        guard weight>0 else { return result }
        let candidateBudget=min(weight,budget*3)
        var used=0, slots=[Int:Int]()
        var depths=[Float]()
        slots.reserveCapacity(min(weight,budget)); depths.reserveCapacity(min(weight,budget))
        result.indices.reserveCapacity(min(weight,budget))
        for (range,n) in tiles {
            let draws=(used+n)*candidateBudget/weight-used*candidateBudget/weight
            used+=n
            for k in 0..<draws {
                // Sample the centre of each bounded stratum, not every nth
                // original point; dense blocks do not dominate distant blocks.
                let idx=range.lowerBound+(2*k+1)*range.count/(2*draws)
                let raw=cloud.points[idx]
                let v=view.local(scene(SIMD3(raw.x,raw.y,raw.z)))
                result.visitedPoints+=1
                guard view.visible(v), raw.w.isFinite else { continue }
                let uv=view.pixel(v)
                let column=min(columns-1,max(0,Int(uv.x/pitchX)))
                let row=min(rows-1,max(0,Int(uv.y/pitchY)))
                let id=row*columns+column
                if let slot=slots[id] {
                    if v.z<depths[slot] { result.indices[slot]=idx; depths[slot]=v.z }
                } else if result.indices.count<budget {
                    slots[id]=result.indices.count; result.indices.append(idx); depths.append(v.z)
                }
            }
        }
        return result
    }
}
