import Foundation

@main struct OrbitUserCameraCheck {
    static func close(_ a:SIMD3<Float>,_ b:SIMD3<Float>)->Bool { ((a-b)*(a-b)).sum() < 1e-7 }
    static func main() {
        var c=OrbitUserCamera()
        let base=c, initial=base.basis
        c.pan(dx:45,dy:33,shortSide:360)
        precondition(!close(c.eye,base.eye) && close(c.eye-base.eye,c.target-base.target))
        let before=c
        c.orbit(dx:76,dy:30,shortSide:360)
        precondition(close(before.target,c.target) && !close(c.eye,before.eye))
        let rotated=c
        c.twist(0.6)
        precondition(close(c.eye,rotated.eye) && !close(c.basis.right,rotated.basis.right))
        c.zoom(2)
        precondition(abs(c.distance-base.distance/2)<0.0001 && close(c.target,before.target))
        let m0=SIMD3<Double>(8,-3,5), m1=SIMD3<Double>(-2,7,6), a=0.7, b=0.22
        let sc0=SIMD3(m0.x,m0.z,-m0.y), sc1=SIMD3(m1.x,m1.z,-m1.y)
        let world=SIMD3<Double>(c.target)/a+sc0, distance=Double(c.distance)/a
        c.rebase(from:m0,scale:a,to:m1,scale:b)
        let delta=world-(SIMD3<Double>(c.target)/b+sc1)
        precondition((delta*delta).sum()<1e-9 && abs(Double(c.distance)/b-distance)<1e-5)
        precondition(OrbitUserCamera.gridMetres(sceneScale:0.5)==0.125 && OrbitUserCamera.gridMetres(sceneScale:0)==nil)
        let fixed=c
        c.pan(dx:.nan,dy:1,shortSide:100); c.zoom(-2); c.twist(.infinity)
        precondition(c==fixed)
        precondition(abs((initial.right*initial.up).sum())<1e-5)
        print("PASS actual orbit camera transform: pan, orbit, twist, magnify, live-coordinate rebase, grid scale, invalid input")
    }
}
