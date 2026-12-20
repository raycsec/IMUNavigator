import CoreImage
import CoreVideo
import ImageIO
import Metal
import QuartzCore
import Foundation

nonisolated struct CameraPacket: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let orientation: CGImagePropertyOrientation
    let projection: TrailProjection?
    let timestamp: Double
    let completion: @MainActor @Sendable (ProjectedTrail?) -> Void
}

// At most one GPU submission and one replaceable input per window.
nonisolated final class CameraFrameQueue: @unchecked Sendable {
    private let worker = DispatchQueue(label:"com.raysec.camera.compose",qos:.userInitiated)
    private let lock = NSLock()
    private var pending: CameraPacket?
    private var busy = false
    private var generation: UInt64 = 0
    private let layer: CAMetalLayer
    private let device: MTLDevice
    private var commands: MTLCommandQueue?
    private var context: CIContext?
    private let rgb = CGColorSpaceCreateDeviceRGB()

    init(layer: CAMetalLayer, device: MTLDevice) {
        self.layer = layer
        self.device = device
    }

    func cancel() {
        lock.withLock {
            generation &+= 1
            pending = nil
        }
    }

    func submit(_ packet: CameraPacket) {
        let start = lock.withLock {
            pending = packet
            guard !busy else { return false }
            busy = true
            return true
        }
        if start { schedule() }
    }

    private func schedule() {
        worker.async { [self] in
            let job: (CameraPacket,UInt64)? = lock.withLock {
                guard let packet = pending else { busy = false; return nil }
                pending = nil
                return (packet,generation)
            }
            guard let (packet,id) = job else { return }
            autoreleasepool { encode(packet,id:id) }
        }
    }

    private func valid(_ id: UInt64) -> Bool { lock.withLock { generation==id } }

    private func encode(_ packet: CameraPacket, id: UInt64) {
        var sent = false
        defer { if !sent { schedule() } }
        guard valid(id) else { return }
        if commands == nil { commands = device.makeCommandQueue() }
        if context == nil { context = CIContext(mtlDevice:device,options:[.cacheIntermediates:false]) }
        guard let context, let command = commands?.makeCommandBuffer() else { return }
        let overlay = packet.projection?.render()
        let image = CIImage(cvPixelBuffer:packet.pixels).oriented(packet.orientation)
        guard valid(id),let drawable = layer.nextDrawable(),valid(id) else { return }
        let size = CGSize(width:CGFloat(drawable.texture.width),height:CGFloat(drawable.texture.height))
        let scale = max(size.width/image.extent.width,size.height/image.extent.height)
        let scaled = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        let crop = CGRect(x:scaled.extent.midX-size.width*0.5,y:scaled.extent.midY-size.height*0.5,
                          width:size.width,height:size.height)
        context.render(scaled,to:drawable.texture,commandBuffer:command,bounds:crop,colorSpace:rgb)
        guard valid(id) else { return }
        let completion = packet.completion
        let timestamp = packet.timestamp
        command.present(drawable)
        command.addCompletedHandler { [self,packet] buffer in
            let rendered = buffer.status == .completed
            withExtendedLifetime(packet) {
                DispatchQueue.main.async { [weak self] in
                    guard self?.valid(id)==true else { return }
                    let current = abs(ProcessInfo.processInfo.systemUptime-timestamp)<0.3
                    completion(rendered && current ? overlay : nil)
                }
            }
            schedule()
        }
        sent = true
        command.commit()
    }
}
