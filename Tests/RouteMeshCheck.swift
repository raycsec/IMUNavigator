import Foundation
import simd

@main struct RouteMeshCheck {
    static func inspect(_ mesh: RouteMesh, inset: Bool) {
        let sides = inset ? 6 : 9
        let count = mesh.vertices.count/16
        let limit = inset ? 768 : 2304
        precondition(mesh.hasRoute && count>0 && count<=limit*sides)
        precondition(mesh.vertices.count==mesh.colors.count && count%sides==0)
        precondition(mesh.faces.count==(count/sides-1)*sides*6*4)
        precondition(mesh.guides.count%32==0)
        for data in [mesh.vertices,mesh.guides,mesh.colors] {
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for offset in stride(from:0,to:raw.count,by:16) {
                    for channel in 0..<3 {
                        let v = raw.loadUnaligned(fromByteOffset:offset+4*channel,as:Float.self)
                        precondition(v.isFinite)
                    }
                }
            }
        }
        mesh.faces.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for offset in stride(from:0,to:raw.count,by:4) {
                let index = raw.loadUnaligned(fromByteOffset:offset,as:UInt32.self)
                precondition(Int(index)<count)
            }
        }
        precondition(mesh.start.y>mesh.floor && mesh.end.y>mesh.floor)
    }

    static func main() {
        typealias Point = SIMD3<Double>
        let empty = RouteMesh.build([],inset:false)
        precondition(!empty.hasRoute && empty.vertices.isEmpty)
        let fixed = RouteMesh.build([.zero,.zero,Point(.nan,1,2)],inset:false)
        precondition(!fixed.hasRoute)
        let turn = [Point.zero,Point(0,0,1),Point(0,0,2),Point(0,0,1),.zero,Point(1,0,0)]
        let long = (0..<20000).map { i -> Point in
            let a = Double(i)*0.001
            return Point(3*cos(a),3*sin(a),a/12)
        }
        for inset in [false,true] {
            let level = RouteMesh.build([.zero,Point(1,0,0),Point(2,0,0)],inset:inset)
            let ringBytes = (inset ? 6 : 9)*16
            precondition(level.colors.count == 3*ringBytes)
            precondition(level.colors.prefix(ringBytes).elementsEqual(level.colors.suffix(ringBytes)))
            inspect(RouteMesh.build(turn,inset:inset),inset:inset)
            let mesh = RouteMesh.build(long,inset:inset)
            inspect(mesh,inset:inset)
            precondition(mesh.project(long.first!)==mesh.start && mesh.project(long.last!)==mesh.end)
            precondition(mesh.project(Point(.nan,0,0))==nil && empty.project(.zero)==nil)
            precondition(mesh.end.y>mesh.start.y && length(mesh.end)<1 && length(mesh.start)<1)
            print("PASS bounded route mesh",inset,mesh.vertices.count/16,"vertices")
        }
    }
}
