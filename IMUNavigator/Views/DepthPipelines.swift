import Metal
import Foundation

nonisolated final class DepthPipelines: @unchecked Sendable {
    let unpack: MTLComputePipelineState
    let fixture: MTLComputePipelineState
    let project: MTLRenderPipelineState
    let depth: MTLDepthStencilState

    init?(device: MTLDevice) {
        do {
            let library = try device.makeLibrary(source:Self.source,options:nil)
            guard let kernel = library.makeFunction(name:"reconstruct"),
                  let synthetic = library.makeFunction(name:"fixture") else { return nil }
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
            fixture = try device.makeComputePipelineState(function:synthetic)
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
        float3 base = mix(float3(0.16f,0.5f,0.98f),float3(0.18f,1.0f,0.78f),height);
        out.tint = mix(base,float3(0.97f,0.94f,0.68f),smoothstep(0.6f,1.6f,delta.y));
        out.tint *= clamp(1.3f-0.085f*p.w,0.63f,1.0f);
        return out;
    }

    fragment float4 roundPoint(Dot point [[stage_in]],float2 uv [[point_coord]]) {
        if (distance(uv,float2(0.5f))>0.5f) discard_fragment();
        return float4(point.tint,1.0f);
    }
    """#
}
