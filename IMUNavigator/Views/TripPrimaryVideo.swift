import AVFoundation
import CoreImage
import CoreMedia
import QuartzCore
import CoreVideo
import Metal
import SceneKit
import UIKit

/// An immutable sample handed to the renderer on MainActor only after its
/// associated GPU command completed. No recording, external storage or network.
nonisolated struct TripImmutableSample: @unchecked Sendable {
    let value: CMSampleBuffer
    init(_ value:CMSampleBuffer) {self.value=value}
}
private nonisolated struct TripVideoTarget: @unchecked Sendable {
    let image: CVPixelBuffer, wrapper: CVMetalTexture, sample: TripImmutableSample
}

@MainActor final class TripPrimaryVideo {
    let device:MTLDevice
    private let queue:MTLCommandQueue
    private var textureCache:CVMetalTextureCache
    private var pool:CVPixelBufferPool?
    private var format:CMVideoFormatDescription?
    private var depth:MTLTexture?
    private var width=0,height=0
    private var ticket:UInt64=0
    private var busy=false
    private(set) var invalid=false
    weak var sink:TripPiPPlayer?
    init?(device:MTLDevice,sink:TripPiPPlayer) {
        guard let queue=device.makeCommandQueue() else {return nil}
        var c:CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,device,nil,&c)==kCVReturnSuccess,let c else {return nil}
        self.device=device;self.queue=queue;textureCache=c;self.sink=sink
    }

    func cancel() {ticket &+= 1;busy=false}
    // Hard-cap the entire pool, not just in-flight submissions; the video
    // renderer may still own several previous surfaces.
    private func prepare(_ w:Int,_ h:Int,needsDepth:Bool)->Bool {
        if pool != nil && width==w && height==h && (!needsDepth || depth != nil) {return true}
        var newPool:CVPixelBufferPool?
        let attr:[CFString:Any]=[kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey:w,kCVPixelBufferHeightKey:h,kCVPixelBufferMetalCompatibilityKey:true,
            kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]]
        guard CVPixelBufferPoolCreate(nil,nil,attr as CFDictionary,&newPool)==kCVReturnSuccess else {return false}
        if needsDepth {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:w,height:h,mipmapped:false)
            desc.usage = .renderTarget;desc.storageMode = .private
            guard let d=device.makeTexture(descriptor:desc) else {return false};depth=d
        } else {depth=nil}
        pool=newPool;format=nil;width=w;height=h
        return true
    }
    /// At most one GPU command in flight; callers coalesce real changes. Do not
    /// capture UIKit overlays, underlying apps, camera audio or screen content.
    @discardableResult func draw(on view:UIView, size:CGSize, needsDepth:Bool,
        encode:(MTLTexture,MTLTexture?,MTLCommandBuffer)->Bool,
        completed:@escaping @MainActor (Bool)->Void)->Bool {
        guard !busy,!invalid,let sink,sink.wantsSource,!sink.isShowing,
              view.window?.windowScene?.activationState == .foregroundActive,
              size.width.isFinite,size.height.isFinite,min(size.width,size.height)>1 else {return false}
        let w=max(2,Int(size.width.rounded())),h=max(2,Int(size.height.rounded()))
        guard max(w,h)<=2048,prepare(w,h,needsDepth:needsDepth),let pool else {invalid=true;return false}
        var image:CVPixelBuffer?
        let limit=[kCVPixelBufferPoolAllocationThresholdKey:4] as CFDictionary
        let allocation=CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,limit,&image)
        if allocation==kCVReturnWouldExceedAllocationThreshold {return false}
        guard allocation==kCVReturnSuccess,let image else {invalid=true;return false}
        var wrapper:CVMetalTexture?
        let usage:MTLTextureUsage = [.shaderRead,.shaderWrite,.renderTarget]
        let options = [kCVMetalTextureUsage:usage.rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(nil,textureCache,image,options,.bgra8Unorm,w,h,0,&wrapper)==kCVReturnSuccess,
              let wrapper,let tex=CVMetalTextureGetTexture(wrapper),let cmd=queue.makeCommandBuffer() else {invalid=true;return false}
        if format==nil {
            var f:CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:image,formatDescriptionOut:&f)==noErr else {invalid=true;return false}
            format=f
        }
        guard let format else {invalid=true;return false}
        var timing=CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:CMClockGetTime(CMClockGetHostTimeClock()),decodeTimeStamp:.invalid)
        var sample:CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:image,formatDescription:format,
                sampleTiming:&timing,sampleBufferOut:&sample)==noErr,let sample else {invalid=true;return false}
        if let a=CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:true),CFArrayGetCount(a)>0 {
            let d=unsafeBitCast(CFArrayGetValueAtIndex(a,0),to:CFMutableDictionary.self)
            CFDictionarySetValue(d,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        guard encode(tex,depth,cmd) else {invalid=true;return false}
        let target=TripVideoTarget(image:image,wrapper:wrapper,sample:TripImmutableSample(sample))
        let token=ticket;busy=true
        cmd.addCompletedHandler { [weak self,weak view] buffer in
            let ok=buffer.status == .completed
            Task { @MainActor in
                guard let self,self.ticket==token,let view else {return}
                self.busy=false
                if !ok {self.invalid=true}
                let shown=ok && (self.sink?.presentPrimary(target.sample.value,on:view) == true)
                withExtendedLifetime(target) {completed(shown)}
            }
        }
        cmd.commit();return true
    }
}

/// An existing, full-size orbit viewport becomes the real inline video output:
/// transfer its existing scene + POV rather than running a second camera/scene
/// or putting a hidden playback view behind the traditional renderer.
@MainActor final class TripOrbitVideo {
    private let producer:TripPrimaryVideo, renderer:SCNRenderer
    private var queued=false
    private var lastDraw = -Double.infinity
    private var pending:Task<Void,Never>?
    private weak var view:SCNView?
    let scene:SCNScene
    let pointOfView:SCNNode
    var rendererPointOfView:SCNNode? { renderer.pointOfView }
    private(set) var presenting=false
    var onFailure: (() -> Void)?
    init?(view:SCNView,sink:TripPiPPlayer) {
        guard let device=view.device,let scene=view.scene,let pov=view.pointOfView,
              let producer=TripPrimaryVideo(device:device,sink:sink) else {return nil}
        self.view=view;self.producer=producer;self.scene=scene;pointOfView=pov
        renderer=SCNRenderer(device:device,options:nil)
        renderer.scene=scene;renderer.pointOfView=pov
        // Keep the existing direct renderer until the first real video frame is accepted.
    }
    func belongs(to sink:TripPiPPlayer?) ->Bool {producer.sink === sink}
    func restore() {
        pending?.cancel();pending=nil;queued=false;producer.cancel()
        guard let view else {return}
        producer.sink?.detached(view)
        renderer.delegate=nil; renderer.scene=nil;view.scene=scene;view.pointOfView=pointOfView
        presenting=false;self.view=nil
    }
    func draw() {
        guard let view,view.window?.windowScene?.activationState == .foregroundActive,!producer.invalid else {return}
        queued=true
        guard pending==nil else {return}
        let fps=max(1,min(60,view.preferredFramesPerSecond))
        let delay=max(0,lastDraw+1/Double(fps)-CACurrentMediaTime())
        pending=Task { @MainActor [weak self,weak view] in
            if delay>0 {try? await Task.sleep(for:.seconds(delay))}
            guard !Task.isCancelled,let self,let view,self.view === view else {return}
            self.pending=nil
            guard self.queued else {return}
            self.queued=false;self.lastDraw=CACurrentMediaTime()
            let size=view.bounds.size
            guard min(size.width,size.height)>1 else {return}
            let scale=min(view.contentScaleFactor,1600/max(size.width,size.height))
            self.renderer.delegate=view.delegate
            let accepted=self.producer.draw(on:view,size:.init(width:size.width*scale,height:size.height*scale),needsDepth:true,
                encode:{ color,depth,command in
                let pass=MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture=color;pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor=MTLClearColor(red:0.04,green:0.06,blue:0.08,alpha:1)
                pass.depthAttachment.texture=depth;pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare;pass.depthAttachment.clearDepth=1
                self.renderer.render(atTime:self.lastDraw,viewport:CGRect(x:0,y:0,width:color.width,height:color.height),
                                     commandBuffer:command,passDescriptor:pass)
                return true
            },completed:{ [weak self,weak view] shown in
                guard let self,let view else {return}
                if shown && !self.presenting {
                    self.presenting=true
                    view.rendersContinuously=false;view.scene=nil
                }
                if self.producer.invalid {self.onFailure?();return}
                if self.queued {self.draw()}
            })
            if !accepted {
                if self.producer.invalid {self.onFailure?()}
                else {self.queued=true}
            }
        }
    }
}
