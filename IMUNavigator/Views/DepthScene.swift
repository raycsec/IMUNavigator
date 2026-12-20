import ARKit
import CoreVideo
import MetalKit
import SwiftUI
import simd

struct DepthScene: View {
    let session: ARSession
    var enabled = true
    var preview = false
    @Environment(\.scenePhase) private var phase
    @AppStorage("modelBackend") private var backend = "ane"
    @State private var visible = false

    init(session: ARSession, enabled: Bool = true, preview: Bool = false) {
        self.session = session
        self.enabled = enabled
        #if DEBUG && targetEnvironment(simulator)
        self.preview = preview || ProcessInfo.processInfo.arguments.contains("--preview-depth")
        #endif
    }

    var body: some View {
        DepthViewport(session:session, active:visible && (enabled || preview) && phase == .active,
                      preview:preview, sharingGPU:backend=="auto")
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}

private struct DepthViewport: UIViewRepresentable {
    let session: ARSession
    let active: Bool
    let preview: Bool
    let sharingGPU: Bool

    func makeUIView(context: Context) -> DepthSurface { DepthSurface(frame:.zero) }

    func updateUIView(_ view: DepthSurface, context: Context) {
        view.configure(session:session,active:active,preview:preview,sharingGPU:sharingGPU)
    }

    static func dismantleUIView(_ view: DepthSurface, coordinator: ()) { view.stop() }
}

private nonisolated struct SurfaceTextures: @unchecked Sendable {
    let depth: CVMetalTexture
    let quality: CVMetalTexture
}

private final class DepthSurface: UIView, MTKViewDelegate {
    private struct Camera {
        var pose: simd_float4x4
        var lens: SIMD4<Float>
        var grid: SIMD4<UInt32>
    }
    private struct Orbit {
        var origin: SIMD4<Float>
        var right: SIMD4<Float>
        var up: SIMD4<Float>
        var back: SIMD4<Float>
        var projection: SIMD4<Float>
    }

    private static let columns = 128
    private static let rows = 96
    private static let slices = 6
    private static var pipelineTask: Task<DepthPipelines?,Never>?
    private let permit = DispatchSemaphore(value:1)
    private let metal = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
    private let message = UILabel()
    private let badge = UILabel()
    private weak var session: ARSession?
    private var pipelines: DepthPipelines?
    private var pipelineUnavailable = false
    private var queue: MTLCommandQueue?
    private var points: MTLBuffer?
    private var cache: CVMetalTextureCache?
    private var active = false
    private var preview = false
    private var sharingGPU = false
    private var running = false
    private var cursor = 0
    private var count = 0
    private var stamp = -Double.infinity
    private var blockedUntil = -Double.infinity
    private var previous = matrix_identity_float4x4
    private var forward = SIMD3<Float>(0,0,-1)
    private var yaw: Float = 0.33
    private var pitch: Float = 0.46
    private var radius: Float = 5.1

    override init(frame: CGRect) {
        super.init(frame:frame)
        clipsToBounds = true
        backgroundColor = UIColor(red:0.02,green:0.065,blue:0.09,alpha:0.93)
        metal.isPaused = true
        metal.depthStencilPixelFormat = .depth32Float
        metal.clearColor = MTLClearColor(red:0.02,green:0.065,blue:0.09,alpha:1)
        metal.isUserInteractionEnabled = false
        (metal.layer as? CAMetalLayer)?.developerHUDProperties = ["mode":"disabled"]
        metal.delegate = self
        addSubview(metal)
        let mark = UIImageView(image:UIImage(systemName:"cube"))
        mark.tintColor = .systemMint
        mark.contentMode = .scaleAspectFit
        badge.font = .systemFont(ofSize:11,weight:.semibold)
        badge.textColor = .white
        let title = UIStackView(arrangedSubviews:[mark,badge])
        title.axis = .horizontal
        title.spacing = 5
        title.alignment = .center
        title.isUserInteractionEnabled = false
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        message.textAlignment = .center
        message.font = .systemFont(ofSize:11,weight:.medium)
        message.textColor = .secondaryLabel.resolvedColor(with:UITraitCollection(userInterfaceStyle:.dark))
        message.numberOfLines = 2
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant:14),
            mark.heightAnchor.constraint(equalToConstant:14),
            title.leadingAnchor.constraint(equalTo:leadingAnchor,constant:14),
            title.topAnchor.constraint(equalTo:topAnchor,constant:12),
            message.centerYAnchor.constraint(equalTo:centerYAnchor),
            message.leadingAnchor.constraint(equalTo:leadingAnchor,constant:8),
            message.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-8)
        ])
        isAccessibilityElement = true
        accessibilityLabel = "局部三维点云"
        accessibilityHint = "拖动旋转，双指缩放，轻点两次还原"
        addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:))))
        let reset = UITapGestureRecognizer(target:self,action:#selector(resetView))
        reset.numberOfTapsRequired = 2
        addGestureRecognizer(reset)
        NotificationCenter.default.addObserver(self,selector:#selector(environmentChanged),
            name:ProcessInfo.thermalStateDidChangeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(environmentChanged),
            name:.NSProcessInfoPowerStateDidChange,object:nil)
        guard let device = metal.device else { pipelineUnavailable = true; show("Metal 不可用"); return }
        points = device.makeBuffer(length:Self.columns*Self.rows*Self.slices*16,options:.storageModePrivate)
        queue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)
        show("正在准备点云")
        if Self.pipelineTask == nil {
            Self.pipelineTask = Task.detached(priority:.utility) { DepthPipelines(device:device) }
        }
        Task { [weak self] in
            let compiled = await DepthSurface.pipelineTask?.value
            self?.pipelines = compiled
            self?.pipelineUnavailable = compiled == nil
            self?.updateActivity()
        }
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        metal.frame = bounds
        if preview { metal.setNeedsDisplay() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateActivity()
    }

    func configure(session: ARSession, active: Bool, preview: Bool, sharingGPU: Bool) {
        guard self.session !== session || self.active != active || self.preview != preview || self.sharingGPU != sharingGPU else { return }
        if self.session !== session || self.preview != preview { clearCloud() }
        self.session = session
        self.active = active
        self.preview = preview
        self.sharingGPU = sharingGPU
        badge.text = preview ? "模拟点云" : "LiDAR · 3D"
        updateActivity()
    }

    func stop() {
        active = false
        updateActivity()
        metal.delegate = nil
        session = nil
    }

    @objc private nonisolated func environmentChanged() {
        Task { @MainActor [weak self] in self?.updateActivity() }
    }

    private func updateActivity() {
        let state = ProcessInfo.processInfo
        let hot = state.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let ready = pipelines != nil && queue != nil && points != nil && (cache != nil || preview)
        let start = active && window != nil && !hot && ready
        let rate = sharingGPU || state.isLowPowerModeEnabled || state.thermalState == .fair ? 10 : 20
        if metal.preferredFramesPerSecond != rate { metal.preferredFramesPerSecond = rate }
        if metal.enableSetNeedsDisplay != preview { metal.enableSetNeedsDisplay = preview }
        let paused = !start || preview
        if metal.isPaused != paused { metal.isPaused = paused }
        if !start {
            if running {
                clearCloud()
                if let cache { CVMetalTextureCacheFlush(cache,0) }
            }
            show(!active ? "已暂停" : hot ? "温控暂停" : pipelineUnavailable ? "点云渲染不可用" : "等待点云")
        } else if !running {
            show("等待深度")
            if preview { metal.setNeedsDisplay() }
        }
        running = start
    }

    private func clearCloud() {
        count = 0
        cursor = 0
        stamp = -.infinity
    }

    private func show(_ text: String?) {
        if message.text == text { return }
        message.text = text
        message.isHidden = text == nil
        metal.alpha = text == nil ? 1 : 0.03
        accessibilityValue = text ?? badge.text
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let d = gesture.translation(in:self)
        yaw -= Float(d.x)*0.012
        pitch = min(1.35,max(-0.60,pitch+Float(d.y)*0.012))
        gesture.setTranslation(.zero,in:self)
        if preview { metal.setNeedsDisplay() }
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        radius = min(10,max(1.6,radius/Float(max(0.1,gesture.scale))))
        gesture.scale = 1
        if preview { metal.setNeedsDisplay() }
    }

    @objc private func resetView() {
        yaw = 0.33
        pitch = 0.46
        radius = 5.1
        if preview { metal.setNeedsDisplay() }
    }

    private func texture(_ pixelBuffer: CVPixelBuffer, format: MTLPixelFormat) -> CVMetalTexture? {
        guard let cache else { return nil }
        var result: CVMetalTexture?
        let code = CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixelBuffer,nil,format,
            CVPixelBufferGetWidth(pixelBuffer),CVPixelBufferGetHeight(pixelBuffer),0,&result)
        return code == kCVReturnSuccess ? result : nil
    }

    private func snapshot() -> (Camera,SurfaceTextures?,Double)? {
        var camera = Camera(pose:matrix_identity_float4x4,lens:.zero,
            grid:SIMD4(UInt32(Self.columns),UInt32(Self.rows),UInt32(cursor),UInt32(ARConfidenceLevel.high.rawValue)))
        if preview {
            camera.pose.columns.3 = SIMD4(0,1.35,3,1)
            return (camera,nil,0)
        }
        guard let frame = session?.currentFrame, case .normal = frame.camera.trackingState,
              abs(ProcessInfo.processInfo.systemUptime-frame.timestamp)<0.3 else {
            clearCloud()
            show("等待稳定追踪")
            return nil
        }
        guard frame.timestamp>stamp,frame.timestamp>=blockedUntil else { return nil }
        guard let data = frame.sceneDepth, let confidence = data.confidenceMap else {
            clearCloud()
            show("等待 LiDAR 深度")
            return nil
        }
        let depth = data.depthMap
        let w = CVPixelBufferGetWidth(depth)
        let h = CVPixelBufferGetHeight(depth)
        guard w>0,h>0,w==CVPixelBufferGetWidth(confidence),h==CVPixelBufferGetHeight(confidence),
              CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8,
              let z = texture(depth,format:.r32Float),let quality = texture(confidence,format:.r8Unorm) else {
            clearCloud()
            show("深度纹理不可用")
            return nil
        }
        camera.pose = frame.camera.transform
        let dt = frame.timestamp-stamp
        if dt>0.35 || length(camera.pose.columns.3-previous.columns.3)>0.65 {
            clearCloud()
        } else if abs(dot(simd_quatf(camera.pose).vector,simd_quatf(previous).vector))<cos(Float(dt)*1.4) {
            blockedUntil = frame.timestamp+0.35
            clearCloud()
            show("请放慢转动")
            return nil
        }
        camera.grid.z = UInt32(cursor)
        let size = frame.camera.imageResolution
        let k = frame.camera.intrinsics
        let sx = Float(w)/Float(size.width)
        let sy = Float(h)/Float(size.height)
        camera.lens = SIMD4(k[0].x*sx,k[1].y*sy,k[2].x*sx,k[2].y*sy)
        return (camera,SurfaceTextures(depth:z,quality:quality),frame.timestamp)
    }

    private func orbit(_ pose: simd_float4x4) -> Orbit {
        let horizontal = SIMD3(-pose.columns.2.x,0,-pose.columns.2.z)
        if length(horizontal)>0.25 { forward = normalize(horizontal) }
        let up = SIMD3<Float>(0,1,0)
        let side = cross(forward,up)
        let back = side*sin(yaw)-forward*cos(yaw)
        let right = normalize(cross(up,back))
        let direction = back*cos(pitch)+up*sin(pitch)
        let origin = pose.columns.3+SIMD4(forward*2.0-up*0.35,0)
        let size = metal.drawableSize
        let aspect = Float(size.width/max(1,size.height))
        let projection = SIMD4<Float>(1.60/max(0.1,aspect),1.60,radius,min(4,max(2,Float(size.height)*0.006)))
        return Orbit(origin:origin,right:SIMD4(right,0),up:SIMD4(cross(direction,right),0),
                     back:SIMD4(direction,0),projection:projection)
    }

    func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard running, view.window != nil, view.bounds.width>0, view.bounds.height>0,
              let pipelines, let queue, let points, permit.wait(timeout:.now()) == .success else { return }
        var sent = false
        defer { if !sent { permit.signal() } }
        guard let (capture,textures,time) = snapshot(),let command = queue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor,let drawable = view.currentDrawable,
              let compute = command.makeComputeCommandEncoder() else { return }
        var camera = capture
        let batch = Self.columns*Self.rows
        let kernel = preview ? pipelines.fixture : pipelines.unpack
        compute.setComputePipelineState(kernel)
        if let textures {
            compute.setTexture(CVMetalTextureGetTexture(textures.depth),index:0)
            compute.setTexture(CVMetalTextureGetTexture(textures.quality),index:1)
        }
        compute.setBuffer(points,offset:cursor*batch*16,index:0)
        compute.setBytes(&camera,length:MemoryLayout<Camera>.stride,index:1)
        compute.dispatchThreadgroups(MTLSize(width:Self.columns/8,height:Self.rows/8,depth:1),
                                    threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        compute.endEncoding()
        guard let renderer = command.makeRenderCommandEncoder(descriptor:pass) else { return }
        var eye = orbit(camera.pose)
        count = preview ? 1 : min(Self.slices,count+1)
        renderer.setRenderPipelineState(pipelines.project)
        renderer.setDepthStencilState(pipelines.depth)
        renderer.setVertexBuffer(points,offset:0,index:0)
        renderer.setVertexBytes(&eye,length:MemoryLayout<Orbit>.stride,index:1)
        renderer.drawPrimitives(type:.point,vertexStart:0,vertexCount:batch*count)
        renderer.endEncoding()
        command.present(drawable)
        let tracker = permit
        #if DEBUG && targetEnvironment(simulator)
        if preview && !stamp.isFinite {
            command.addCompletedHandler { completed in
                guard completed.status == .completed else {
                    let reason = completed.error?.localizedDescription ?? "Metal command incomplete"
                    try? reason.write(to:URL.documentsDirectory.appendingPathComponent("depth.error"),
                                      atomically:true,encoding:.utf8)
                    return
                }
                let url = URL.documentsDirectory.appendingPathComponent("depth.ready")
                try? Data("ready".utf8).write(to:url,options:.atomic)
            }
        }
        #endif
        command.addCompletedHandler { _ in
            withExtendedLifetime(textures) { _ = tracker.signal() }
        }
        sent = true
        command.commit()
        previous = camera.pose
        stamp = time
        cursor = preview ? 0 : (cursor+1)%Self.slices
        show(nil)
    }
}
