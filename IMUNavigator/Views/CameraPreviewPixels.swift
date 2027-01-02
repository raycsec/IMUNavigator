import CoreImage
import CoreVideo
import Metal

/// Actual camera pixel entry point, kept independent of a live session for Apple
/// readback tests with synthetic color targets. No image leaves the drawable.
nonisolated enum CameraPreviewPixels {
    static func render(_ pixels:CVPixelBuffer,framing:CameraFraming,context:CIContext,
                       texture:MTLTexture,command:MTLCommandBuffer,rgb:CGColorSpace)->Bool {
        let image=CIImage(cvPixelBuffer:pixels)
        let size=CGSize(width:texture.width,height:texture.height)
        guard let transform=framing.ciPixels(source:.init(image.extent.width,image.extent.height),
                                             drawable:.init(size.width,size.height)) else { return false }
        return write(image.transformed(by:transform.affine),context:context,texture:texture,command:command,rgb:rgb)
    }

    /// Core Image uses logical bottom-left pixels. A drawable/Metal blit uses
    /// top-first rows. Specify the storage policy at the destination — never
    /// change the AR display transform, inverse depth sample, or focus point.
    static func write(_ image:CIImage,context:CIContext,texture:MTLTexture,
                      command:MTLCommandBuffer,rgb:CGColorSpace)->Bool {
        let destination=CIRenderDestination(mtlTexture:texture,commandBuffer:command)
        destination.isFlipped=true
        destination.colorSpace=rgb
        let area=CGRect(x:0,y:0,width:texture.width,height:texture.height)
        do {
            _ = try context.startTask(toRender:image,from:area,to:destination,at:.zero)
            return true // encoded on the caller's buffer; caller commits/presents once
        } catch { return false }
    }
}
