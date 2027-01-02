import Foundation
import UIKit
import SceneKit
import Metal
import QuartzCore

/// Video output of the *same* scene graph used by SpatialScene(inset:true).
/// No hidden SCNView, capture session, alternate PiP controller, or UIWindow.
/// The player requires an independently visible real primary media surface.
@MainActor final class TripInsetNative {
    private let device:MTLDevice
    private let queue:MTLCommandQueue
    private let renderer:SCNRenderer
    private let graph=SpatialScene.State()
    private var color:MTLTexture?, depth:MTLTexture?, readback:MTLBuffer?
    private var busy=false

    init?() {
        guard let gpu=MTLCreateSystemDefaultDevice(),let q=gpu.makeCommandQueue() else {return nil}
        device=gpu;queue=q;renderer=SCNRenderer(device:gpu,options:nil)
        let scene=SCNScene()
        let camera=graph.makeDisplayGraph(scene,inset:true)
        camera.camera?.projectionDirection = .vertical
        renderer.scene=scene;renderer.pointOfView=camera
    }
    private func buffers(_ w:Int,_ h:Int,_ row:Int)->Bool {
        if color?.width==w,color?.height==h,depth != nil,readback != nil {return true}
        func texture(_ format:MTLPixelFormat)->MTLTexture? {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:w,height:h,mipmapped:false)
            d.usage = .renderTarget;d.storageMode = .private
            return device.makeTexture(descriptor:d)
        }
        guard let c=texture(.bgra8Unorm),let d=texture(.depth32Float),
              let buffer=device.makeBuffer(length:row*h,options:.storageModeShared) else {return false}
        color=c;depth=d;readback=buffer;return true
    }

    /// Caller checked the navigation scene's actual inline presentation. Also
    /// check application state immediately before submitting any GPU command.
    /// No repeat timer, no waitUntilCompleted or pixel readback on main.
    func render(_ packet:TripInsetPacket,eligible:()->Bool) async -> TripScenePlate? {
        guard !busy,eligible(),UIApplication.shared.applicationState == .active,!Task.isCancelled else {return nil}
        let w=packet.width,h=packet.height,row=((w*4+255)/256)*256
        let cap=TripPiPPixels.viewport(TripPiPPixels.maximumWidth)
        guard w<=cap.width,h<=cap.height,buffers(w,h,row),let color,let depth,let readback,let cmd=queue.makeCommandBuffer() else {return nil}
        graph.installInsetPacket(packet)
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=color;pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor=MTLClearColor(red:0.035,green:0.055,blue:0.078,alpha:1)
        pass.depthAttachment.texture=depth;pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare;pass.depthAttachment.clearDepth=1
        renderer.render(atTime:CACurrentMediaTime(),viewport:CGRect(x:0,y:0,width:w,height:h),commandBuffer:cmd,passDescriptor:pass)
        guard let blit=cmd.makeBlitCommandEncoder() else {return nil}
        blit.copy(from:color,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),sourceSize:MTLSize(width:w,height:h,depth:1),
                  to:readback,destinationOffset:0,destinationBytesPerRow:row,destinationBytesPerImage:row*h)
        blit.endEncoding()
        guard eligible(),UIApplication.shared.applicationState == .active,!Task.isCancelled else {return nil}
        busy=true
        let result:TripScenePlate? = await withCheckedContinuation { continuation in
            cmd.addCompletedHandler { buffer in
                guard buffer.status == .completed else {continuation.resume(returning:nil);return}
                let data=Data(bytes:readback.contents(),count:row*h)
                let plate=TripScenePlate(width:w,height:h,stride:row,bytes:data)
                continuation.resume(returning:plate.hasSceneContrast ? plate : nil)
            }
            cmd.commit()
        }
        busy=false
        return Task.isCancelled ? nil : result
    }
}
