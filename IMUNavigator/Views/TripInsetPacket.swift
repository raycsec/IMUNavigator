import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
import CoreFoundation
#endif

/// Immutable results of the production inset's RouteMesh and default orbit
/// camera. This is display data only, never navigation input. Both the native
/// SceneKit graph and the no-background-GPU rendition consume this packet.
nonisolated struct TripInsetPacket: Sendable {
    let path:[TripPiPFrame.Point]
    let points:[SIMD4<Float>]
    let mesh:RouteMesh
    let guideIndices:Data
    let viewport:OrbitViewport
    let width:Int, height:Int
    init(_ frame:TripPiPFrame) {
        var accepted=[TripPiPFrame.Point](), gap=true
        for item in frame.path.prefix(640) {
            guard TripPiPFrame.finite(item.p) else {gap=true;continue}
            accepted.append(.init(p:item.p,gap:item.gap || gap));gap=false
        }
        path=accepted
        points=frame.cloud.prefix(1600).enumerated().compactMap { i,p in
            guard TripPiPFrame.finite(p) else {return nil}
            let w=frame.cloudWeights.indices.contains(i) ? frame.cloudWeights[i] : 1
            return SIMD4(SIMD3<Float>(p),w.isFinite ? min(1,max(0.15,w)) : 0.15)
        }
        mesh=RouteMesh.build(accepted.map(\.p),inset:true,
            boundedBreaks:Set(accepted.indices.filter {$0>0 && accepted[$0].gap}),
            emptySceneExtent:accepted.isEmpty ? points.map { SIMD3(Double($0.x),Double($0.y),Double($0.z)) } : [])
        let n=mesh.guides.count/MemoryLayout<SIMD3<Float>>.stride
        guideIndices=Array(0..<UInt32(n)).withUnsafeBytes {Data($0)}
        // The previous card was 169 pt wide, with 8 pt of horizontal
        // padding on either side and a 90 pt-high SpatialScene: 153:90.
        (width,height)=TripPiPPixels.viewport(TripPiPPixels.width(for:frame.canvasWidth))
        let pose=OrbitUserCamera(),b=pose.basis,f=tan(21*Float.pi/180)
        viewport=OrbitViewport(eye:pose.eye,right:b.right,up:b.up,back:b.back,
            tanX:f*Float(width)/Float(height),tanY:f,width:width,height:height)
    }
    #if canImport(CoreGraphics)
    /// Orthographic 2D shortcuts change visible shape under zoom and distort
    /// the cloud. Use the actual perspective of the inset, including clipping.
    func draw(in ctx:CGContext,body:CGRect) {
        let v=viewport
        func scene(_ p:SIMD3<Double>)->SIMD3<Float> {
            let q=(p-mesh.center)*mesh.scale;return SIMD3(Float(q.x),Float(q.z),Float(-q.y))
        }
        func pixel(_ p:SIMD3<Float>)->CGPoint {
            let xy=v.pixel(v.local(p));return CGPoint(x:body.minX+CGFloat(xy.x)/CGFloat(width)*body.width,
                                             y:body.minY+CGFloat(xy.y)/CGFloat(height)*body.height)
        }
        func edge(_ a:SIMD3<Float>,_ b:SIMD3<Float>) {
            guard let (l,h)=v.clip(a,b) else {return}
            ctx.move(to:pixel(a+(b-a)*l));ctx.addLine(to:pixel(a+(b-a)*h))
        }
        ctx.saveGState();defer {ctx.restoreGState()};ctx.clip(to:body)
        for major in [false,true] {
            ctx.setLineWidth(0.8);ctx.setStrokeColor(red:0.52,green:0.66,blue:0.77,alpha:major ? 0.44 : 0.15)
            ctx.beginPath()
            let divisions=OrbitUserCamera.halfGridDivisions
            for n in -divisions...divisions where (n%4==0)==major {
                let d=Float(n)/Float(divisions)
                edge(SIMD3(d,mesh.floor,-1),SIMD3(d,mesh.floor,1));edge(SIMD3(-1,mesh.floor,d),SIMD3(1,mesh.floor,d))
            }
            ctx.strokePath()
        }
        for p in points {
            let pos=scene(SIMD3(Double(p.x),Double(p.y),Double(p.z)))
            guard v.visible(v.local(pos)) else {continue}
            let d=pixel(pos),w=CGFloat(p.w)
            ctx.setFillColor(red:0.32+0.16*w,green:0.45+0.16*w,blue:0.54+0.17*w,alpha:0.74*(0.18+0.37*w))
            ctx.fillEllipse(in:CGRect(x:d.x-1.4,y:d.y-1.4,width:2.8,height:2.8))
        }
        let zs=path.map { $0.p.z },lo=zs.min() ?? 0,hi=zs.max() ?? 0
        ctx.setLineWidth(3.5);ctx.setLineCap(.round)
        for i in path.indices.dropFirst() where !path[i].gap {
            let f=hi-lo<0.05 ? 0.33 : (zs[i]-lo)/(hi-lo)
            ctx.setStrokeColor(red:0.43+0.47*f,green:0.61+0.34*f,blue:0.73+0.25*f,alpha:1)
            ctx.beginPath();edge(scene(path[i-1].p),scene(path[i].p));ctx.strokePath()
        }
        func mark(_ p:SIMD3<Float>,_ r:CGFloat) {
            guard v.visible(v.local(p)) else {return}
            let d=pixel(p);ctx.fillEllipse(in:CGRect(x:d.x-r,y:d.y-r,width:2*r,height:2*r))
        }
        if !path.isEmpty {
            ctx.setFillColor(red:0.50,green:0.66,blue:0.75,alpha:1);mark(mesh.start,3.5)
            ctx.setFillColor(gray:1,alpha:1);mark(mesh.end,5)
        }
    }
    #endif
}

/// Immutable copy of the small SceneKit render, not the underlying full camera
/// image or a screenshot of any app. The producer never mutates it after delivery.
nonisolated struct TripScenePlate: Sendable {
    let width:Int,height:Int,stride:Int,bytes:Data
    /// Reject uninitialised/blank native output rather than documenting it as
    /// an original scene. Scan a bounded lattice across rows, ignoring stride
    /// padding and alpha; a solid colour is never proof of 3D content.
    var hasSceneContrast:Bool {
        guard width>=4,height>=4,width<=TripPiPPixels.viewport(TripPiPPixels.maximumWidth).width,
              height<=TripPiPPixels.viewport(TripPiPPixels.maximumWidth).height,stride>=width*4,stride<=6144,
              bytes.count==stride*height else {return false}
        return bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            var low=255,hi=0
            for y in Swift.stride(from:0,to:height,by:max(1,height/80)) {
                for x in Swift.stride(from:0,to:width,by:max(1,width/120)) {
                    let j=y*stride+4*x,l=(Int(raw[j])+2*Int(raw[j+1])+Int(raw[j+2]))/4
                    low=min(low,l);hi=max(hi,l)
                    if hi-low>=18 {return true}
                }
            }
            return false
        }
    }
    #if canImport(CoreGraphics)
    var image:CGImage? {
        guard width>0,height>0,stride>=width*4,bytes.count==stride*height,
              let provider=CGDataProvider(data:bytes as CFData) else {return nil}
        return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:stride,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo.byteOrder32Little.union(.init(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue)),
            provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
    #endif
}
