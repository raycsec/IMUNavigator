import CoreImage
import CoreVideo
import Metal
import Foundation

/// Native Mac runner with Metal. No camera, real image or permissions required.
/// Read actual texture rows produced by the application's Core Image render path.
@main struct CameraFramingAppleCheck {
    typealias Point=SIMD2<Double>
    static func main() {
        guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else { fatalError("Apple Metal device required for camera readback") }
        let context=CIContext(mtlDevice:device),rgb=CGColorSpaceCreateDeviceRGB()
        var raw:CVPixelBuffer?
        let opts=[kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any],
                  kCVPixelBufferMetalCompatibilityKey as String:true] as CFDictionary
        precondition(CVPixelBufferCreate(nil,128,96,kCVPixelFormatType_32BGRA,opts,&raw)==kCVReturnSuccess)
        let pixels=raw!
        precondition(CVPixelBufferLockBaseAddress(pixels,[])==kCVReturnSuccess)
        for y in 0..<96 { for x in 0..<128 {
            let p=CVPixelBufferGetBaseAddress(pixels)!.advanced(by:y*CVPixelBufferGetBytesPerRow(pixels)+4*x).assumingMemoryBound(to:UInt8.self)
            p[0]=0;p[1]=y<48 ? 0 : 255;p[2]=x<64 ? 0 : 255;p[3]=255
        }}
        CVPixelBufferUnlockBaseAddress(pixels,[])
        func check(_ framing:CameraFraming,_ w:Int,_ h:Int,_ topRight:(r:Bool,g:Bool)) {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
            desc.storageMode = .private; desc.usage=[.shaderRead,.shaderWrite,.renderTarget]
            let texture=device.makeTexture(descriptor:desc)!,command=queue.makeCommandBuffer()!
            precondition(CameraPreviewPixels.render(pixels,framing:framing,context:context,texture:texture,command:command,rgb:rgb))
            let row=(w*4+255)/256*256, buffer=device.makeBuffer(length:row*h,options:.storageModeShared)!
            let blit=command.makeBlitCommandEncoder()!
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(x:0,y:0,z:0),sourceSize:.init(width:w,height:h,depth:1),to:buffer,
                      destinationOffset:0,destinationBytesPerRow:row,destinationBytesPerImage:row*h)
            blit.endEncoding();command.commit();command.waitUntilCompleted();precondition(command.status == .completed)
            let x=w*4/5,y=h/5
            let p=buffer.contents().advanced(by:y*row+x*4).assumingMemoryBound(to:UInt8.self)
            precondition((p[2]>128)==topRight.r && (p[1]>128)==topRight.g && p[3]>240,"Unexpected texture quadrant at \(x),\(y): \(p[2]),\(p[1])")
            let pick=CameraFocusTarget(tap:Point(Double(x)+0.5,Double(y)+0.5),viewport:Point(Double(w),Double(h)),framing:framing,stamp:4,now:4.03)!
            precondition((pick.sensor.x>0.5)==topRight.r && (pick.sensor.y>0.5)==topRight.g)
        }
        check(CameraFraming(a:1,b:0,c:0,d:1.5,tx:0,ty: -0.25)!,160,80,(true,false))
        check(CameraFraming(a:-1,b:0,c:0,d:-1.5,tx:1,ty:1.25)!,160,80,(false,true))
        check(CameraFraming(a:0,b:1,c: -1.5,d:0,tx:1.25,ty:0)!,80,160,(false,false))
        check(CameraFraming(a:0,b: -1,c:1.5,d:0,tx: -0.25,ty:1)!,80,160,(true,true))
        print("PASS camera CoreVideo→Core Image→Metal drawable texture readback vs. selected sensor quadrants in four orientations")
    }
}
