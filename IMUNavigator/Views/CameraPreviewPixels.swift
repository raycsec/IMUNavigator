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
        context.render(image.transformed(by:transform.affine),to:texture,commandBuffer:command,
                       bounds:CGRect(origin:.zero,size:size),colorSpace:rgb)
        return true
    }
}
