import CoreImage
import CoreVideo
import Metal
import Foundation

/// Test storage origins independently before testing the entire live preview entry.
/// All data below are synthetic. The production renderer does no CPU readback.
@main struct CameraFramingAppleCheck {
    typealias Point=SIMD2<Double>
    enum Tile:Int { case black=0,red,green,yellow }
    static func tile(_ r:UInt8,_ g:UInt8)->Tile { Tile(rawValue:(r>128 ? 1 : 0)+(g>128 ? 2 : 0))! }

    static func main() {
        guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else { fatalError("Apple Metal device required for camera readback") }
        let context=CIContext(mtlDevice:device),rgb=CGColorSpaceCreateDeviceRGB()
        let sw=128,sh=96
        var raw:CVPixelBuffer?
        let opts=[kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any],
                  kCVPixelBufferMetalCompatibilityKey as String:true] as CFDictionary
        precondition(CVPixelBufferCreate(nil,sw,sh,kCVPixelFormatType_32BGRA,opts,&raw)==kCVReturnSuccess)
        let pixels=raw!
        precondition(CVPixelBufferLockBaseAddress(pixels,[])==kCVReturnSuccess)
        for y in 0..<sh { for x in 0..<sw {
            let p=CVPixelBufferGetBaseAddress(pixels)!.advanced(by:y*CVPixelBufferGetBytesPerRow(pixels)+4*x).assumingMemoryBound(to:UInt8.self)
            p[0]=0;p[1]=y<sh/2 ? 0 : 255;p[2]=x<sw/2 ? 0 : 255;p[3]=255
        }}
        CVPixelBufferUnlockBaseAddress(pixels,[])

        // Source boundary: isolate one raw texel at its expected CI logical
        // location; 1×1 output has no row-order ambiguity and uses no MTL blit.
        let source=CIImage(cvPixelBuffer:pixels)
        let canonical:[Tile]=[.black,.red,.green,.yellow] // visual TL, TR, BL, BR
        for i in 0..<4 {
            let sx=(i%2==0 ? sw/5 : sw*4/5),sy=(i<2 ? sh/5 : sh*4/5)
            let logical=CGRect(x:sx,y:sh-1-sy,width:1,height:1)
            let one=source.cropped(to:logical).transformed(by:CGAffineTransform(translationX:-logical.minX,y:-logical.minY))
            var rgba=[UInt8](repeating:0,count:4)
            rgba.withUnsafeMutableBytes { bytes in
                context.render(one,toBitmap:bytes.baseAddress!,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),format:.RGBA8,colorSpace:rgb)
            }
            precondition(tile(rgba[0],rgba[1])==canonical[i] && rgba[3]>240,"CV→CI logical source origin mismatch at raw \(sx),\(sy): \(rgba)")
        }

        // Identical to the presentable drawable path. No test-side row reversal.
        func read(_ w:Int,_ h:Int,_ encode:(MTLTexture,MTLCommandBuffer)->Bool)->(MTLBuffer,Int) {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
            desc.storageMode = .private; desc.usage=[.shaderRead,.shaderWrite,.renderTarget]
            let texture=device.makeTexture(descriptor:desc)!,command=queue.makeCommandBuffer()!
            precondition(encode(texture,command))
            let row=(w*4+255)/256*256,buffer=device.makeBuffer(length:row*h,options:.storageModeShared)!
            let blit=command.makeBlitCommandEncoder()!
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(x:0,y:0,z:0),sourceSize:.init(width:w,height:h,depth:1),to:buffer,
                      destinationOffset:0,destinationBytesPerRow:row,destinationBytesPerImage:row*h)
            blit.endEncoding();command.commit();command.waitUntilCompleted();precondition(command.status == .completed)
            return (buffer,row)
        }
        func assertPixel(_ bytes:(MTLBuffer,Int),_ x:Int,_ y:Int,_ expected:Tile,_ name:String) {
            let p=bytes.0.contents().advanced(by:y*bytes.1+x*4).assumingMemoryBound(to:UInt8.self)
            precondition(tile(p[2],p[1])==expected && p[3]>240,"\(name): expected \(expected) at texture col,row \(x),\(y), got R=\(p[2]) G=\(p[1]) A=\(p[3])")
        }

        // Destination boundary alone: no CV buffer, frame sensor or affine.
        // The upper half in logical CI coordinates must be in the first Metal rows.
        let size=32
        let top=CIImage(color:CIColor(red:0,green:1,blue:0)).cropped(to:CGRect(x:0,y:size/2,width:size,height:size/2))
        let bottom=CIImage(color:CIColor(red:1,green:0,blue:0)).cropped(to:CGRect(x:0,y:0,width:size,height:size))
        let bands=read(size,size) { texture,command in
            CameraPreviewPixels.write(top.composited(over:bottom),context:context,texture:texture,command:command,rgb:rgb)
        }
        for x in [0,size-1] {
            assertPixel(bands,x,0,.green,"CI→Metal top row");assertPixel(bands,x,size-1,.red,"CI→Metal bottom row")
        }

        // Independent face-by-face expectations for the four rotations, not
        // calculated by the affine under test. Preserve previous top-right samples.
        func check(_ name:String,_ framing:CameraFraming,_ w:Int,_ h:Int,_ expected:[Tile]) {
            let out=read(w,h) { texture,command in
                CameraPreviewPixels.render(pixels,framing:framing,context:context,texture:texture,command:command,rgb:rgb)
            }
            for i in 0..<4 {
                let x=i%2==0 ? w/5 : w*4/5,y=i<2 ? h/5 : h*4/5
                assertPixel(out,x,y,expected[i],name)
                let pick=CameraFocusTarget(tap:Point(Double(x)+0.5,Double(y)+0.5),viewport:Point(Double(w),Double(h)),framing:framing,stamp:4,now:4.03)!
                let rawTile=Tile(rawValue:(pick.sensor.x>0.5 ? 1 : 0)+(pick.sensor.y>0.5 ? 2 : 0))!
                precondition(rawTile==expected[i],"\(name): incorrect raw focus quadrant at \(x),\(y)")
            }
        }
        check("landscape right",CameraFraming(a:1,b:0,c:0,d:1.5,tx:0,ty: -0.25)!,160,80, [.black,.red,.green,.yellow])
        check("landscape left",CameraFraming(a:-1,b:0,c:0,d:-1.5,tx:1,ty:1.25)!,160,80, [.yellow,.green,.red,.black])
        check("portrait",CameraFraming(a:0,b:1,c: -1.5,d:0,tx:1.25,ty:0)!,80,160, [.green,.black,.yellow,.red])
        check("portrait upside down",CameraFraming(a:0,b: -1,c:1.5,d:0,tx: -0.25,ty:1)!,80,160, [.red,.yellow,.black,.green])
        check("portrait mirrored",CameraFraming(a:0,b:1,c:1.5,d:0,tx:-0.25,ty:0)!,80,160, [.black,.green,.red,.yellow])
        // Offset the crop enough that the left samples now come from the *right*
        // source half. A centered crop would incorrectly restore black and green.
        check("offset crop",CameraFraming(a:3,b:0,c:0,d:1.25,tx:-1.65,ty:-0.1)!,160,80, [.red,.red,.yellow,.yellow])
        print("PASS camera CV→CI source, CI→Metal row origin, 24 real drawable samples and matching focus points (four orientations, mirror, asymmetric crop)")
    }
}
