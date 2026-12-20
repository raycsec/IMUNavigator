import Metal
import Foundation
import CoreVideo
import QuartzCore
import simd

nonisolated struct DepthCamera: Sendable {
    var pose: simd_float4x4
    var lens: SIMD4<Float>
    var grid: SIMD4<UInt32>
}

nonisolated struct DepthOrbit: Sendable {
    let origin: SIMD4<Float>
    let right: SIMD4<Float>
    let up: SIMD4<Float>
    let back: SIMD4<Float>
    let projection: SIMD4<Float>
}

nonisolated struct DepthSource: @unchecked Sendable {
    let depth: CVPixelBuffer
    let quality: CVPixelBuffer
}

nonisolated struct DepthJob: @unchecked Sendable {
    let camera: DepthCamera
    let eye: DepthOrbit
    let source: DepthSource?
    let drawable: CAMetalDrawable
    let zBuffer: MTLTexture
    let count: Int
    let epoch: UInt64
    let firstPreview: Bool
}

nonisolated final class DepthRenderer: @unchecked Sendable {
    static let capacity = 128*96*6
    private let work = DispatchQueue(label:"com.raysec.depth.encode",qos:.userInitiated,autoreleaseFrequency:.workItem)
    private let queue: MTLCommandQueue
    private let points: MTLBuffer
    private let pipelines: DepthPipelines
    private let cache: CVMetalTextureCache?
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    var supportsDepth: Bool { cache != nil }

    init?(device: MTLDevice, pipelines: DepthPipelines) {
        guard let queue = device.makeCommandQueue(maxCommandBufferCount:1),
              let points = device.makeBuffer(length:Self.capacity*16,options:.storageModePrivate) else { return nil }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)
        self.cache = cache
        self.pipelines = pipelines
        self.queue = queue
        self.points = points
    }

    func invalidate(_ generation: UInt64) {
        lock.withLock { epoch = generation }
        work.async { [self] in
            if let cache, valid(generation) { CVMetalTextureCacheFlush(cache,0) }
        }
    }

    private func valid(_ generation: UInt64) -> Bool { lock.withLock { generation == epoch } }

    private func texture(_ buffer: CVPixelBuffer, _ format: MTLPixelFormat) -> CVMetalTexture? {
        guard let cache else { return nil }
        var result: CVMetalTexture?
        let code = CVMetalTextureCacheCreateTextureFromImage(nil,cache,buffer,nil,format,
            CVPixelBufferGetWidth(buffer),CVPixelBufferGetHeight(buffer),0,&result)
        return code == kCVReturnSuccess ? result : nil
    }

    private struct RetainedMaps: @unchecked Sendable {
        let source: DepthSource
        let depth: CVMetalTexture
        let quality: CVMetalTexture
    }

    typealias Completion = @MainActor @Sendable (String?) -> Void

    func submit(_ job: DepthJob, completion: @escaping Completion) {
        work.async { [self] in
            guard encode(job,completion:completion) else {
                DispatchQueue.main.async { completion("深度渲染不可用") }
                return
            }
        }
    }

    private func encode(_ job: DepthJob, completion: @escaping Completion) -> Bool {
        guard valid(job.epoch), let command = queue.makeCommandBuffer() else { return false }
        var camera = job.camera
        let w = Int(camera.grid.x), h = Int(camera.grid.y), slot = Int(camera.grid.z)
        let batch = w*h
        guard batch*max(slot+1,job.count)<=Self.capacity else { return false }
        var retained: RetainedMaps?
        if let source = job.source {
            guard let z = texture(source.depth,.r32Float),
                  let quality = texture(source.quality,.r8Unorm) else { return false }
            retained = RetainedMaps(source:source,depth:z,quality:quality)
        }
        guard let compute = command.makeComputeCommandEncoder() else { return false }
        if let retained {
            guard let z = CVMetalTextureGetTexture(retained.depth),
                  let confidence = CVMetalTextureGetTexture(retained.quality) else {
                compute.endEncoding()
                return false
            }
            compute.setComputePipelineState(pipelines.unpack)
            compute.setTexture(z,index:0)
            compute.setTexture(confidence,index:1)
        } else if let fixture = pipelines.fixture {
            compute.setComputePipelineState(fixture)
        } else {
            compute.endEncoding()
            return false
        }
        compute.setBuffer(points,offset:slot*batch*16,index:0)
        compute.setBytes(&camera,length:MemoryLayout<DepthCamera>.stride,index:1)
        compute.dispatchThreadgroups(MTLSize(width:w/8,height:h/8,depth:1),
                                     threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        compute.endEncoding()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = job.drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red:0.058,green:0.078,blue:0.106,alpha:1)
        pass.depthAttachment.texture = job.zBuffer
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let draw = command.makeRenderCommandEncoder(descriptor:pass) else { return false }
        var eye = job.eye
        draw.setRenderPipelineState(pipelines.project)
        draw.setDepthStencilState(pipelines.depth)
        draw.setVertexBuffer(points,offset:0,index:0)
        draw.setVertexBytes(&eye,length:MemoryLayout<DepthOrbit>.stride,index:1)
        draw.drawPrimitives(type:.point,vertexStart:0,vertexCount:batch*job.count)
        draw.endEncoding()
        guard valid(job.epoch) else { return false }
        command.present(job.drawable)
        #if DEBUG && targetEnvironment(simulator)
        let firstPreview = job.firstPreview
        #endif
        command.addCompletedHandler { [retained] completed in
            withExtendedLifetime(retained) {
                let ok = completed.status == .completed
                #if DEBUG && targetEnvironment(simulator)
                if firstPreview {
                    let name = ok ? "depth.ready" : "depth.error"
                    let value = ok ? "ready" : (completed.error?.localizedDescription ?? "Metal command incomplete")
                    try? value.write(to:URL.documentsDirectory.appendingPathComponent(name),atomically:true,encoding:.utf8)
                }
                #endif
                DispatchQueue.main.async { completion(ok ? nil : "点云渲染中断") }
            }
        }
        command.commit()
        return true
    }
}

nonisolated final class DepthPipelines: @unchecked Sendable {
    let unpack: MTLComputePipelineState
    let fixture: MTLComputePipelineState?
    let project: MTLRenderPipelineState
    let depth: MTLDepthStencilState

    init?(device: MTLDevice) {
        do {
            let library = try device.makeLibrary(source:Self.source,options:nil)
            guard let kernel = library.makeFunction(name:"reconstruct") else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.vertexFunction = library.makeFunction(name:"projectPoint")
            descriptor.fragmentFunction = library.makeFunction(name:"roundPoint")
            let z = MTLDepthStencilDescriptor()
            z.depthCompareFunction = .less
            z.isDepthWriteEnabled = true
            guard let test = device.makeDepthStencilState(descriptor:z) else { return nil }
            unpack = try device.makeComputePipelineState(function:kernel)
            #if DEBUG && targetEnvironment(simulator)
            guard let synthetic = library.makeFunction(name:"fixture") else { return nil }
            fixture = try device.makeComputePipelineState(function:synthetic)
            #else
            fixture = nil
            #endif
            project = try device.makeRenderPipelineState(descriptor:descriptor)
            depth = test
        } catch {
            #if DEBUG && targetEnvironment(simulator)
            try? error.localizedDescription.write(to:URL.documentsDirectory.appendingPathComponent("depth.error"),
                                                  atomically:true,encoding:.utf8)
            #endif
            return nil
        }
    }

    private static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct Camera {
        float4x4 pose;
        float4 lens;
        uint4 grid;
    };

    kernel void reconstruct(texture2d<float, access::read> sensor [[texture(0)]],
                            texture2d<float, access::read> quality [[texture(1)]],
                            device float4 *points [[buffer(0)]],
                            constant Camera &camera [[buffer(1)]],
                            uint2 id [[thread_position_in_grid]]) {
        uint slot = id.y * camera.grid.x + id.x;
        float2 scale = float2(sensor.get_width(),sensor.get_height()) / float2(camera.grid.xy);
        float2 jitter = float2(camera.grid.z & 1u, (camera.grid.z >> 1) & 1u) * 0.5f + 0.25f;
        uint2 pixel = uint2((float2(id) + jitter) * scale);
        float d = sensor.read(pixel).x;
        float confidence = round(quality.read(pixel).x * 255.0f);
        if (!(d > 0.2f && d < 6.0f) || confidence != float(camera.grid.w)) {
            points[slot] = float4(0.0f);
            return;
        }
        float2 ray = (float2(pixel)+0.5f-camera.lens.zw) / camera.lens.xy;
        float4 world = camera.pose * float4(ray.x*d, -ray.y*d, -d, 1.0f);
        points[slot] = float4(world.xyz,d);
    }

    kernel void fixture(device float4 *points [[buffer(0)]],
                        constant Camera &camera [[buffer(1)]],
                        uint2 id [[thread_position_in_grid]]) {
        float2 uv = (float2(id)+0.5f)/float2(camera.grid.xy);
        float x = 4.2f*(uv.x-0.5f);
        float3 p;
        if (uv.y<0.49f) p=float3(x,0.0f,uv.y*7.5f-1.0f);
        else if (uv.y<0.72f) p=float3(x,(uv.y-0.49f)*10.0f,-1.0f);
        else if (uv.y<0.84f) p=float3(-2.1f,(uv.y-0.72f)*19.0f,uv.x*3.7f-1.0f);
        else if (uv.y<0.92f) p=float3(0.65f+x*0.42f,0.83f,(uv.y-0.84f)*12.5f+0.15f);
        else p=float3(0.65f+x*0.42f,(uv.y-0.92f)*10.4f,1.15f);
        points[id.y*camera.grid.x+id.x]=float4(p,3.0f-p.z);
    }

    struct Orbit {
        float4 origin;
        float4 right;
        float4 up;
        float4 back;
        float4 projection;
    };
    struct Dot {
        float4 clip [[position]];
        float radius [[point_size]];
        float3 tint;
    };

    vertex Dot projectPoint(uint id [[vertex_id]], device const float4 *points [[buffer(0)]],
                            constant Orbit &eye [[buffer(1)]]) {
        float4 p = points[id];
        float3 delta = p.xyz - eye.origin.xyz;
        float z = eye.projection.z - dot(delta,eye.back.xyz);
        Dot out;
        float x = dot(delta,eye.right.xyz)*eye.projection.x;
        float y = dot(delta,eye.up.xyz)*eye.projection.y;
        out.clip = float4(x,y,1.005f*z-0.1f,z);
        if (p.w<=0.0f || dot(delta,delta)>42.25f) out.clip = float4(3,3,3,1);
        out.radius = clamp(eye.projection.w*4.8f/max(1.0f,z),1.25f,7.0f);
        float height = smoothstep(-1.4f,0.9f,delta.y);
        float3 base = mix(float3(0.36f,0.54f,0.69f),float3(0.72f,0.85f,0.91f),height);
        out.tint = mix(base,float3(0.90f,0.95f,0.98f),smoothstep(0.6f,1.6f,delta.y));
        out.tint *= clamp(1.3f-0.085f*p.w,0.63f,1.0f);
        return out;
    }

    fragment float4 roundPoint(Dot point [[stage_in]],float2 uv [[point_coord]]) {
        if (distance(uv,float2(0.5f))>0.5f) discard_fragment();
        return float4(point.tint,1.0f);
    }
    """#
}
