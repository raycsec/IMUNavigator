import Foundation

/// Local display space only. No sensor, navigation state or route samples are mutated.
nonisolated struct OrbitUserCamera: Equatable, Sendable {
    typealias V = SIMD3<Float>
    var target: V = .zero
    private(set) var distance: Float = 3.05
    private(set) var yaw: Float = 0.65
    private(set) var pitch: Float = 0.49
    private(set) var roll: Float = 0
    static let halfGridDivisions = 16
    static func gridMetres(sceneScale: Double) -> Double? {
        guard sceneScale.isFinite, sceneScale>0 else { return nil }
        return 1/(Double(halfGridDivisions)*sceneScale)
    }
    var basis: (right:V, up:V, back:V) {
        let sy=sin(yaw), cy=cos(yaw), sp=sin(pitch), cp=cos(pitch), sr=sin(roll), cr=cos(roll)
        let right=V(cy,0,-sy), up=V(-sy*sp,cp,-cy*sp)
        return (right*cr+up*sr, up*cr-right*sr, V(sy*cp,sp,cy*cp))
    }
    var eye: V { target+basis.back*distance }
    mutating func pan(dx: Float,dy: Float,shortSide: Float) {
        guard dx.isFinite,dy.isFinite,shortSide.isFinite,shortSide>0 else { return }
        let unit=2*distance*tan(21*Float.pi/180)/shortSide, b=basis
        target += (b.up*dy-b.right*dx)*unit
    }
    mutating func orbit(dx: Float,dy: Float,shortSide: Float) {
        guard dx.isFinite,dy.isFinite,shortSide.isFinite,shortSide>0 else { return }
        let gain=Float.pi/shortSide
        yaw=(yaw-dx*gain).remainder(dividingBy:2*Float.pi)
        pitch=min(1.55,max(-1.55,pitch+dy*gain))
    }
    mutating func twist(_ angle: Float) {
        guard angle.isFinite else { return }
        roll=(roll+angle).remainder(dividingBy:2*Float.pi)
    }
    mutating func zoom(_ factor: Float) {
        guard factor.isFinite,factor>0 else {return}
        distance=min(128,max(0.012,distance/factor))
    }
    /// The route uses a centred, scaled SceneKit coordinate system. Persist a
    /// manual inspection in metres across changes in the live route bounds.
    mutating func rebase(from original:SIMD3<Double>, scale a:Double,
                         to current:SIMD3<Double>, scale b:Double) {
        guard a.isFinite,b.isFinite,a>0,b>0 else {return}
        let shift=original-current, ratio=b/a
        let q=SIMD3<Double>(target)*ratio + SIMD3(shift.x,shift.z,-shift.y)*b
        let d=Double(distance)*ratio
        guard q.x.isFinite,q.y.isFinite,q.z.isFinite,d.isFinite else {return}
        target=V(q)
        distance=min(128,max(0.012,Float(d)))
    }
}
