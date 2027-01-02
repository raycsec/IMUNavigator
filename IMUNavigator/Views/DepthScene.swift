import ARKit
import CoreVideo
import MetalKit
import SwiftUI
import simd

struct DepthScene: View {
    let session: ARSession
    var enabled = true
    var preview = false
    let memory: CloudSnapshot?
    let origin: SIMD3<Double>?
    let worldYaw: Double
    let singleFrameOnly: Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage("modelBackend") private var backend = "ane"
    @State private var visible = false

    init(session: ARSession, enabled: Bool = true, preview: Bool = false,
         memory: CloudSnapshot? = nil, origin: SIMD3<Double>? = nil, worldYaw: Double = 0, singleFrameOnly: Bool = false) {
        self.session = session
        self.enabled = enabled
        self.memory = memory
        self.origin = origin
        self.worldYaw = worldYaw
        self.singleFrameOnly = singleFrameOnly
        #if DEBUG && targetEnvironment(simulator)
        self.preview = preview || ProcessInfo.processInfo.arguments.contains("--preview-depth")
        #endif
    }

    var body: some View {
        DepthViewport(session:session, active:visible && (enabled || preview) && phase == .active,
                      preview:preview, sharingGPU:backend=="auto",memory:memory,origin:origin,worldYaw:worldYaw,singleFrameOnly:singleFrameOnly)
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}

private struct DepthViewport: UIViewRepresentable {
    let session: ARSession
    let active: Bool
    let preview: Bool
    let sharingGPU: Bool
    let memory: CloudSnapshot?
    let origin: SIMD3<Double>?
    let worldYaw: Double
    let singleFrameOnly: Bool

    func makeUIView(context: Context) -> DepthSurface { DepthSurface(frame:.zero) }

    func updateUIView(_ view: DepthSurface, context: Context) {
        view.configure(session:session,active:active,preview:preview,sharingGPU:sharingGPU,
                       memory:memory,origin:origin,worldYaw:worldYaw,singleFrameOnly:singleFrameOnly)
    }

    static func dismantleUIView(_ view: DepthSurface, coordinator: ()) { view.stop() }
}

private final class DepthSurface: UIView, MTKViewDelegate {
    private static var pipelineTask: Task<DepthPipelines?,Never>?
    private let metal = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
    private let message = UILabel()
    private let badge = UILabel()
    private weak var session: ARSession?
    private var renderer: DepthRenderer?
    private var pipelineUnavailable = false
    private var epoch: UInt64 = 0
    private var inFlight = false
    private var pendingPreview = false
    private var reduced = false
    private var slices: Int { reduced ? 3 : 6 }
    private var active = false
    private var preview = false
    private var memory: CloudSnapshot?
    private var origin: SIMD3<Double>?
    private var singleFrameOnly = false
    private var previousWasLocal = false
    private var worldYaw = 0.0
    private var missingDepthSince: Double?
    #if DEBUG && targetEnvironment(simulator)
    private var previewAdmission: Task<Void,Never>?
    #endif
    private var testedHistory = false
    private var sharingGPU = false
    private var running = false
    private var cursor = 0
    private var count = 0
    private var stamp = -Double.infinity
    private var previous = matrix_identity_float4x4
    private var forward = SIMD3<Float>(0,0,-1)
    private var yaw: Float = 0.33
    private var pitch: Float = 0.46
    private var radius: Float = 5.1

    override init(frame: CGRect) {
        super.init(frame:frame)
        clipsToBounds = true
        backgroundColor = UIColor(red:0.058,green:0.078,blue:0.106,alpha:0.93)
        metal.isPaused = true
        metal.depthStencilPixelFormat = .depth32Float
        metal.clearColor = MTLClearColor(red:0.058,green:0.078,blue:0.106,alpha:1)
        metal.isUserInteractionEnabled = false
        (metal.layer as? CAMetalLayer)?.developerHUDProperties = ["mode":"disabled"]
        metal.delegate = self
        addSubview(metal)
        let mark = UIImageView(image:UIImage(systemName:"cube"))
        mark.tintColor = UIColor(red:0.725,green:0.851,blue:0.91,alpha:1)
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
        accessibilityLabel = L("局部三维点云")
        accessibilityHint = L("拖动旋转，双指缩放，轻点两次还原")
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
        show("正在准备点云")
        if Self.pipelineTask == nil {
            Self.pipelineTask = Task.detached(priority:.utility) { DepthPipelines(device:device) }
        }
        guard let compilation = Self.pipelineTask else { return }
        Task { [weak self] in
            let renderer = await Task.detached(priority:.utility) { () -> DepthRenderer? in
                guard let pipelines = await compilation.value else { return nil }
                return DepthRenderer(device:device,pipelines:pipelines)
            }.value
            guard let self else { return }
            self.renderer = renderer
            self.pipelineUnavailable = renderer == nil
            renderer?.invalidate(self.epoch)
            self.updateActivity()
        }
    }

    required init?(coder: NSCoder) { return nil }

    override var isHidden: Bool {
        didSet { if oldValue != isHidden { updateActivity() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        metal.frame = bounds
        if preview { metal.setNeedsDisplay() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateActivity()
    }

    func configure(session: ARSession, active: Bool, preview: Bool, sharingGPU: Bool,
                   memory: CloudSnapshot?, origin: SIMD3<Double>?, worldYaw: Double, singleFrameOnly: Bool) {
        let replaced = self.session !== session || self.preview != preview || self.singleFrameOnly != singleFrameOnly
        let changed = self.memory?.revision != memory?.revision
        let moved = self.origin != origin || self.worldYaw != worldYaw
        if changed || replaced { self.memory = memory }
        self.origin = origin
        self.worldYaw = worldYaw
        self.singleFrameOnly = singleFrameOnly
        if preview && (changed || moved) { metal.setNeedsDisplay() }
        guard replaced || self.active != active || self.sharingGPU != sharingGPU else { return }
        if replaced { invalidate(discardMemory:true) }
        self.session = session
        #if DEBUG && targetEnvironment(simulator)
        if preview { SimulatorPreviewAudit.note(active ? "surface-active" : "surface-inactive") }
        #endif
        self.active = active
        self.preview = preview
        self.sharingGPU = sharingGPU
        if replaced {
            if preview { metal.setNeedsDisplay() }
            updateBadge(history:false,live:true)
        }
        updateActivity()
    }

    func stop() {
        active = false
        updateActivity()
        metal.delegate = nil
        session = nil
        memory = nil
    }

    @objc private nonisolated func environmentChanged() {
        Task { @MainActor [weak self] in self?.updateActivity() }
    }

    private func updateActivity() {
        let state = ProcessInfo.processInfo
        let hot = state.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let ready = renderer != nil && (preview || renderer?.supportsDepth == true)
        let start = active && window != nil && !isHidden && !hot && ready
        let reduce = !preview && (sharingGPU || state.isLowPowerModeEnabled || state.thermalState == .fair)
        if reduced != reduce {
            reduced = reduce
            if running && start { invalidate() }
        }
        let rate = reduced ? 10 : 20
        if metal.preferredFramesPerSecond != rate { metal.preferredFramesPerSecond = rate }
        if metal.enableSetNeedsDisplay != preview { metal.enableSetNeedsDisplay = preview }
        let paused = !start || preview
        if metal.isPaused != paused { metal.isPaused = paused }
        if !start {
            if running { invalidate(discardMemory:true) }
            let unavailable = pipelineUnavailable || (renderer != nil && !ready)
            show(!active ? "已暂停" : hot ? "温控暂停" : unavailable ? "点云渲染不可用" : "等待点云")
        } else if !running {
            show("等待深度")
            if preview { metal.setNeedsDisplay() }
        }
        let becameReady = start && !running
        running = start
        #if DEBUG && targetEnvironment(simulator)
        if preview {
            if hot {SimulatorPreviewAudit.note("thermal-pause")}
            if pipelineUnavailable {SimulatorPreviewAudit.note("pipeline-unavailable")}
            if becameReady { startPreviewAdmission() }
            else if !start { previewAdmission?.cancel();previewAdmission=nil }
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Paused MTKView can consume its first invalidation while the layer has
    /// no drawable. No live sensor continuous-loop change or background draws.
    private func startPreviewAdmission() {
        previewAdmission?.cancel()
        SimulatorPreviewAudit.note("renderer-ready")
        previewAdmission = Task { @MainActor [weak self] in
            for attempt in 0..<24 {
                do { try await Task.sleep(for:.milliseconds(min(750,100 + attempt * 75))) }
                catch { return }
                guard let self,self.running,self.preview,self.window != nil else {return}
                if self.stamp.isFinite && (self.memory?.points.isEmpty != false || self.testedHistory) {return}
                if !self.inFlight {self.metal.setNeedsDisplay()}
            }
        }
    }
    #endif

    private func invalidate(discardMemory: Bool = false) {
        epoch &+= 1
        renderer?.invalidate(epoch,discardMemory:discardMemory)
        pendingPreview = false
        testedHistory = false
        missingDepthSince = nil
        previousWasLocal = false
        forward = SIMD3(0,0,-1)
        clearCloud()
    }

    private func clearCloud() {
        count = 0
        cursor = 0
        stamp = -.infinity
    }

    private func updateBadge(history: Bool, live: Bool, local: Bool = false) {
        let text = preview ? L("模拟点云") : local ? L("实时单帧 · 不定位") : !live ? L("记忆点云") : history ? L("实时与记忆") : "LiDAR · 3D"
        guard text != badge.text else { return }
        badge.text = text
        badge.textColor = live ? .white : UIColor(red:0.98,green:0.78,blue:0.48,alpha:1)
        if message.isHidden { accessibilityValue = text }
    }

    private func history() -> DepthHistory? {
        guard let memory, !memory.points.isEmpty, let origin, length(origin).isFinite, worldYaw.isFinite else { return nil }
        let step = reduced ? max(1,(memory.points.count+59_999)/60_000) : 1
        let registration = DepthRegistration(origin:SIMD4(Float(origin.x),Float(origin.y),Float(origin.z),0),
            rotation:SIMD4(Float(cos(worldYaw)),Float(sin(worldYaw)),Float(step),0))
        return DepthHistory(cloud:memory,transform:registration)
    }

    private func show(_ messageKey: String?) {
        let text = messageKey.map(L)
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

    private func snapshot(hasHistory: Bool) -> (DepthCamera,DepthSource?,Double,Bool,simd_float4x4)? {
        var camera = DepthCamera(pose:matrix_identity_float4x4,lens:.zero,
            grid:SIMD4(reduced ? 96 : 128,reduced ? 72 : 96,UInt32(cursor),UInt32(ARConfidenceLevel.high.rawValue)))
        if preview {
            camera.pose.columns.3 = SIMD4(0,1.35,3,1)
            return (camera,nil,0,false,camera.pose)
        }
        guard let frame = session?.currentFrame else { clearCloud(); show("等待深度"); return nil }
        let time = frame.timestamp, age = ProcessInfo.processInfo.systemUptime-time
        let normal: Bool, motionLimited: Bool
        switch frame.camera.trackingState {
        case .normal: normal = true; motionLimited = false
        case .limited(.excessiveMotion): normal = false; motionLimited = true
        default: normal = false; motionLimited = false
        }
        let pose = frame.camera.transform
        let validPose = length_squared(pose.columns.3).isFinite && abs(simd_determinant(pose)-1)<0.1
        let dt = time-stamp
        let rapid = validPose && length_squared(previous.columns.3).isFinite && abs(simd_determinant(previous)-1)<0.1 && dt>0 && dt<=0.35 && stamp.isFinite &&
            (length(pose.columns.3-previous.columns.3)>0.65 ||
            abs(dot(simd_quatf(pose).vector,simd_quatf(previous).vector))<cos(Float(dt)*1.4))
        let measured = frame.sceneDepth
        let mode = DepthDisplayPolicy.select(age:age,normal:normal,motionLimited:motionLimited,
                                            passenger:singleFrameOnly,rapid:rapid,validPose:validPose,
                                            hasDepthFrame:measured?.confidenceMap != nil)
        guard mode != .hidden else { clearCloud(); show("等待 LiDAR 深度"); return nil }
        guard time>stamp else { return nil }
        let local = mode == .currentFrame
        // A local view uses calibrated depth in this one camera frame. No
        // world transform, prior GPU slices or recalled cloud may be rendered.
        if local {
            // We display medium/high quality pixels from this camera frame only. World
            // registration, accumulated slices, and recalled points are not safe here.
            camera.grid.w = UInt32(ARConfidenceLevel.medium.rawValue)
            let size = metal.bounds.size
            guard size.width>0,size.height>0,let orientation=window?.windowScene?.effectiveGeometry.interfaceOrientation,
                  orientation != .unknown,let framing=CameraFraming(frame.displayTransform(for:orientation,viewportSize:size)),
                  let axes=framing.localAxes(view:.init(size.width,size.height)) else { clearCloud(); show("等待深度"); return nil }
            camera.pose = matrix_identity_float4x4
            camera.pose.columns.0 = SIMD4(Float(axes.x.x),Float(axes.x.y),0,0)
            camera.pose.columns.1 = SIMD4(Float(axes.y.x),Float(axes.y.y),0,0)
        } else { camera.pose = pose }
        if local || previousWasLocal || dt>0.35 {
            count = 0; cursor = 0
        }
        camera.grid.z = UInt32(cursor)
        func withoutDepth(_ reason: String) -> (DepthCamera,DepthSource?,Double,Bool,simd_float4x4)? {
            count = 0
            cursor = 0
            let time = frame.timestamp
            let since = missingDepthSince ?? time
            missingDepthSince = since
            guard !local,hasHistory, time-since<1 else { show(reason); return nil }
            return (camera,nil,time,false,pose)
        }
        guard let data = measured, let confidence = data.confidenceMap else {
            return withoutDepth("等待 LiDAR 深度")
        }
        let depth = data.depthMap
        let w = CVPixelBufferGetWidth(depth)
        let h = CVPixelBufferGetHeight(depth)
        guard w>0,h>0,w==CVPixelBufferGetWidth(confidence),h==CVPixelBufferGetHeight(confidence),
              CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8 else {
            return withoutDepth("深度纹理不可用")
        }
        let size = frame.camera.imageResolution
        let k = frame.camera.intrinsics
        guard size.width.isFinite,size.height.isFinite,size.width>0,size.height>0,
              DepthDisplayPolicy.usableLens(fx:k[0].x,fy:k[1].y,cx:k[2].x,cy:k[2].y) else {
            return withoutDepth("等待相机内参")
        }
        let sx = Float(w)/Float(size.width)
        let sy = Float(h)/Float(size.height)
        camera.lens = SIMD4(k[0].x*sx,k[1].y*sy,k[2].x*sx,k[2].y*sy)
        missingDepthSince = nil
        return (camera,DepthSource(depth:depth,quality:confidence),frame.timestamp,local,pose)
    }

    private func orbit(_ pose: simd_float4x4) -> DepthOrbit {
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
        return DepthOrbit(origin:origin,right:SIMD4(right,0),up:SIMD4(cross(direction,right),0),
                     back:SIMD4(direction,0),projection:projection)
    }

    func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) {
        if preview && running && size.width>0 && size.height>0 { view.setNeedsDisplay() }
    }

    func draw(in view: MTKView) {
        guard running,view.window != nil,!isHidden,view.bounds.width>0,view.bounds.height>0,
              let renderer else { return }
        // Live draws sample the newest AR frame. A paused preview only needs one redraw token.
        guard !inFlight else { pendingPreview = preview; return }
        let memory = history()
        guard let (camera,source,time,local,physicalPose) = snapshot(hasHistory:memory != nil) else {return}
        guard let zBuffer = view.currentRenderPassDescriptor?.depthAttachment.texture,
              let drawable = view.currentDrawable else {
            #if DEBUG && targetEnvironment(simulator)
            if preview {SimulatorPreviewAudit.note("drawable-unavailable")}
            #endif
            return
        }
        #if DEBUG && targetEnvironment(simulator)
        if preview {SimulatorPreviewAudit.note("drawable-ready")}
        #endif

        let generation = epoch
        let nextCount = (preview || local) ? 1 : source == nil ? 0 : min(slices,count+1)
        let first = preview && (!stamp.isFinite || (memory != nil && !testedHistory))
        let job = DepthJob(camera:camera,eye:orbit(camera.pose),source:source,history:local ? nil : memory,drawable:drawable,
                           zBuffer:zBuffer,count:nextCount,epoch:generation,preview:preview,firstPreview:first)
        inFlight = true
        renderer.submit(job) { [weak self] failure,historyCount in
            guard let self else { return }
            self.inFlight = false
            defer {
                if self.pendingPreview && self.running && self.preview { self.metal.setNeedsDisplay() }
                self.pendingPreview = false
            }
            guard self.running, self.epoch==generation else { return }
            if let failure {
                #if DEBUG && targetEnvironment(simulator)
                if self.preview {SimulatorPreviewAudit.note("render-failure")}
                #endif
                self.clearCloud()
                self.show(failure)
                return
            }
            self.previousWasLocal = local
            self.previous = physicalPose
            self.stamp = time
            self.count = nextCount
            self.cursor = self.preview || local || nextCount == 0 ? 0 : (self.cursor+1)%self.slices
            if self.preview && historyCount>0 { self.testedHistory = true }
            self.updateBadge(history:historyCount>0,live:nextCount>0,local:local)
            self.show(nil)
        }
    }
}
