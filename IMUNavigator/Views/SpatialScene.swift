import SwiftUI
import Combine
import SceneKit
import MetalKit
import ARKit
import CoreImage
import simd
import ImageIO

private func configureHUD(_ layer: CALayer, enabled: Bool) {
    if let metal = layer as? CAMetalLayer {
        let mode = enabled ? "main" : "disabled"
        if metal.developerHUDProperties?["mode"] as? String != mode {
            metal.developerHUDProperties = ["mode":mode,"logging":"disabled"]
        }
    }
    layer.sublayers?.forEach { configureHUD($0,enabled:enabled) }
}

// The Metal surface is a renderer, not an accessibility container. Keep the
// real focus button and status in the SwiftUI scene, as siblings of the pixels.
// All optical operations still travel through the renderer for this very view.
@MainActor private final class CameraFocusControls: ObservableObject {
    @Published private(set) var state = FocusSelectionState()
    weak var renderer: CameraPixels.Renderer?

    func toggle() {
        if state.armed {
            let ticket=state.clear()
            renderer?.endFocus { [weak self] restored in
                guard let self,!restored,self.state.generation==ticket else { return }
                self.state.restoreFailed(ticket)
            }
        } else { state.arm() }
    }

    func select(_ point:CGPoint) {
        guard let ticket=state.begin(point) else { return }
        guard let renderer else { state.finish(ticket,accepted:false); return }
        renderer.requestFocus(at:point) { [weak self] ok in
            guard let self,self.state.finish(ticket,accepted:ok) else { return }
            UIAccessibility.post(notification:.announcement,argument:L(self.state.noticeKey ?? "当前无法设置对焦区域"))
        }
    }

    // Render size/orientation and lifecycle callbacks can run during a SwiftUI
    // update. Drop obsolete UI work without publishing recursively in that pass.
    func surfaceInvalidated(_ source:CameraPixels.Renderer) {
        guard renderer === source,state.phase != .idle else { return }
        let ticket=state.generation
        Task { @MainActor [weak self,weak source] in
            guard let self,let source,self.renderer === source,self.state.generation==ticket else { return }
            self.state.clear()
        }
    }
}

struct CameraFeed: View {
    let session: ARSession
    let engine: SensorFusionEngine
    var revision: UInt64 = 0
    @StateObject private var focus = CameraFocusControls()

    var body: some View {
        GeometryReader { viewport in
            ZStack(alignment:.topLeading) {
                CameraPixels(session:session,engine:engine,revision:revision,focus:focus)
                    .accessibilityHidden(true)
                // A plain tap does nothing until the user selects metering.
                // Space is the exact Metal viewport, including its real crop.
                if focus.state.armed {
                    Color.clear.contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in focus.select(tap.location) })
                        .accessibilityHidden(true)
                }
                if let point=focus.state.marker {
                    Image(systemName:"viewfinder").font(.title).foregroundStyle(.yellow)
                        .position(point).allowsHitTesting(false).accessibilityHidden(true)
                }
                HStack(alignment:.top,spacing:5) {
                    Button { focus.toggle() } label: {
                        Image(systemName:"viewfinder").frame(width:44,height:44)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.7),in:Capsule())
                    .contentShape(Capsule())
                    .accessibilityLabel(L(focus.state.armed ? "恢复原对焦区域" : "选择相机对焦点"))
                    .accessibilityHint(L("停车后，可轻点实时画面请求此处自动对焦。"))
                    .accessibilityAddTraits(focus.state.armed ? .isSelected : [])
                    .accessibilityIdentifier("camera.focusControl")
                    .accessibilityActions {
                        if focus.state.armed {
                            Button(L("请求画面中央对焦")) {
                                focus.select(CGPoint(x:viewport.size.width/2,y:viewport.size.height/2))
                            }
                        }
                    }
                    if let key=focus.state.noticeKey {
                        Text(verbatim:L(key)).font(.caption).foregroundStyle(.white)
                            .padding(5).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:6))
                            .fixedSize(horizontal:false,vertical:true).allowsHitTesting(false)
                    }
                }.padding(6)
            }.frame(width:viewport.size.width,height:viewport.size.height)
        }
    }
}

private struct CameraPixels: UIViewRepresentable {
    @Environment(\.tripPiPSource) var tripPlayer
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @Environment(\.scenePhase) var phase
    let session: ARSession
    let engine: SensorFusionEngine
    let revision: UInt64
    let focus: CameraFocusControls

    final class Surface: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
        weak var renderer: Renderer?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            renderer?.refresh()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            renderer?.sizeChanged()
        }
    }

    func makeCoordinator() -> Renderer { Renderer(session) }

    func makeUIView(context: Context) -> Surface {
        let view = Surface(frame:.zero)
        view.backgroundColor = .black
        view.renderer = context.coordinator
        context.coordinator.controls = focus
        focus.renderer = context.coordinator
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ view: Surface,context:Context) {
        configureHUD(view.layer,enabled:nativeHUD)
        let renderer = context.coordinator
        renderer.setTripPlayer(tripPlayer)
        renderer.active = phase == .active
        renderer.refresh()
        let trail = renderer.trail
        trail.origin = engine.transit || engine.presentation.riding ? nil : engine.worldOrigin
        if trail.origin == nil { trail.display(nil) }
        trail.worldYaw = engine.worldYaw
        trail.lastTime = engine.visualTimestamp
        trail.destination = engine.guidanceTarget
        if revision == 0 || renderer.revision != revision {
            renderer.revision = revision
            trail.points = engine.trace
            let prefix = engine.priorTrace.count
            var breaks = Set<Int>()
            if prefix > 0 { breaks.insert(prefix) }
            for (index,point) in engine.renderPoints.enumerated() where point.startsNewSegment {
                breaks.insert(prefix+index)
            }
            trail.breaks = breaks
        }
    }

    static func dismantleUIView(_ view: Surface,coordinator:Renderer) {
        view.renderer = nil
        coordinator.stop()
    }

    final class Renderer: NSObject {
        weak var controls: CameraFocusControls?
        let trail = WorldTrail()
        private let session: ARSession
        private weak var view: Surface?
        private var worker: CameraFrameQueue?
        private var media: TripPrimaryVideo?
        private var mediaContext: CIContext?
        private let mediaColor = CGColorSpaceCreateDeviceRGB()
        func setTripPlayer(_ sink:TripPiPPlayer?) {
            if media?.sink === sink {return}
            if let view {media?.sink?.detached(view)}
            media?.cancel();media=nil;mediaContext=nil
            if let sink,sink.wantsSource,let device=(view?.layer as? CAMetalLayer)?.device,
               let producer=TripPrimaryVideo(device:device,sink:sink) {
                media=producer;mediaContext=CIContext(mtlDevice:device,options:[.cacheIntermediates:false])
                worker?.cancel()
            }
        }
        private var link: CADisplayLink?
        private var maxPixels: CGFloat = 1600
        private var lastStamp = -Double.infinity
        private var orientation: UIInterfaceOrientation?
        #if DEBUG
        #if targetEnvironment(simulator)
        // Type-check the identical device validation code against the Apple SDK
        // but never report a synthetic simulator image as hardware evidence.
        private var verifyDeviceGeometry = false
        #else
        private var verifyDeviceGeometry = ProcessInfo.processInfo.arguments.contains("--verify-camera-frame-geometry")
        #endif
        #endif
        private var viewport=CGSize.zero
        private let pointFocus=CameraPointFocus()
        private var displayed:(framing:CameraFraming,stamp:Double)?
        func endFocus(completion:@escaping @MainActor @Sendable (Bool)->Void) { pointFocus.reset(completion:completion) }
        func requestFocus(at p:CGPoint,completion:@escaping @MainActor @Sendable (Bool)->Void) {
            guard active,let view,view.window != nil,view.bounds.size==viewport,
                  orientation==view.window?.windowScene?.effectiveGeometry.interfaceOrientation,
                  let config=session.configuration as? ARWorldTrackingConfiguration,config.isAutoFocusEnabled,
                  let displayed,let target=CameraFocusTarget(tap:.init(p.x,p.y),viewport:.init(viewport.width,viewport.height),
                     framing:displayed.framing,stamp:displayed.stamp,now:ProcessInfo.processInfo.systemUptime) else {
                pointFocus.reset(); completion(false); return
            }
            pointFocus.request(target,completion:completion)
        }
        var revision: UInt64?
        var active = false

        init(_ session: ARSession) { self.session = session }

        func start(_ view: Surface) {
            guard let layer = view.layer as? CAMetalLayer,let device = MTLCreateSystemDefaultDevice() else { return }
            self.view = view
            layer.device = device
            layer.framebufferOnly = false
            layer.pixelFormat = .bgra8Unorm
            worker = CameraFrameQueue(layer:layer,device:device)
            trail.attach(to:view)
            let timer = CADisplayLink(target:self,selector:#selector(capture))
            timer.isPaused = true
            timer.add(to:.main,forMode:.common)
            link = timer
            refresh()
        }

        func stop() {
            setTripPlayer(nil)
            link?.invalidate()
            link = nil
            invalidate()
            worker = nil
            view = nil
        }

        private func invalidate() {
            media?.cancel(); worker?.cancel()
            displayed=nil; pointFocus.reset(); controls?.surfaceInvalidated(self)
            trail.display(nil)
            lastStamp = -.infinity
        }

        func refresh() {
            guard let link else { return }
            let paused = !active || view?.window == nil
            if paused != link.isPaused {
                link.isPaused = paused
                if paused { invalidate() }
            }
            let info = ProcessInfo.processInfo
            let hot = info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            let save = info.isLowPowerModeEnabled || info.thermalState == .fair
            let rate = hot ? 12 : save ? 20 : 30
            if link.preferredFramesPerSecond != rate { link.preferredFramesPerSecond = rate }
            maxPixels = hot ? 960 : save ? 1280 : 1600
            sizeChanged()
        }

        func sizeChanged() {
            guard let view,let layer = view.layer as? CAMetalLayer else { return }
            let bounds = view.bounds.size
            guard min(bounds.width,bounds.height)>0 else { return }
            let scale = min(view.traitCollection.displayScale,maxPixels/max(bounds.width,bounds.height))
            let size = CGSize(width:(bounds.width*scale).rounded(),height:(bounds.height*scale).rounded())
            let screen = view.window?.windowScene?.effectiveGeometry.interfaceOrientation
            media?.sink?.layoutPrimary(on:view)
            if layer.drawableSize != size || orientation != screen || viewport != bounds {
                viewport=bounds
                invalidate()
                layer.drawableSize = size
                orientation = screen
            }
        }

        @objc private func capture() {
            guard active, let view,view.window != nil,let screen = orientation,let worker else { return }
            guard let frame = session.currentFrame,abs(ProcessInfo.processInfo.systemUptime-frame.timestamp)<0.3 else {
                if lastStamp.isFinite { invalidate() }
                return
            }
            guard frame.timestamp>lastStamp else { return }
            lastStamp = frame.timestamp
            guard screen != .unknown,let framing = CameraFraming(frame.displayTransform(for:screen,viewportSize:view.bounds.size)) else { return }
            #if DEBUG
            if verifyDeviceGeometry, case .normal = frame.camera.trackingState {
                verifyDeviceGeometry=false
                precondition(CameraFrameDeviceCheck.agreesWithCamera(frame),"Camera frame geometry disagrees with ARKit projection")
                print("PASS live AR frame/projectPoint: four orientations, off-center selections and local depth axes")
            }
            #endif
            let projection = trail.snapshot(frame,size:view.bounds.size,framing:framing)
            let stamp=frame.timestamp // Never retain ARFrame in a completion.
            let packet = CameraPacket(pixels:frame.capturedImage,framing:framing,
                                      projection:projection,timestamp:stamp) { [weak self] shown,result in
                guard let self,self.active,self.view?.window != nil else { return }
                self.displayed=shown ? (framing,stamp) : nil
                self.trail.display(self.trail.origin == nil ? nil : result)
            }
            if let media,let mediaContext,!media.invalid,media.sink?.wantsSource==true,
               let layer=view.layer as? CAMetalLayer {
                let finished=packet.completion
                _=media.draw(on:view,size:layer.drawableSize,needsDepth:false,encode:{ color,_,command in
                    CameraPreviewPixels.render(packet.pixels,framing:framing,context:mediaContext,texture:color,command:command,rgb:mediaColor)
                },completed:{ [weak self] shown in
                    guard let self,self.active else {return}
                    let valid=shown && abs(ProcessInfo.processInfo.systemUptime-stamp)<0.3
                    finished(valid,valid ? projection?.render() : nil)
                })
                if !media.invalid {return}
                setTripPlayer(nil)
            }
            worker.submit(packet)
        }
    }
}

private nonisolated struct OrbitCloud: Sendable {
    struct Key: Equatable, Sendable {
        let revision: UInt64
        let count: Int
        let limit: Int
    }

    let attributes: Data
    let indices: Data
    let count: Int

    init(_ cloud: CloudSnapshot, selected:[Int]) {
        self.init(count:selected.count) { i in cloud.points[selected[i]] }
    }
    init(_ points:[SIMD4<Float>]) { self.init(count:points.count) { points[$0] } }
    private init(count:Int,point:(Int)->SIMD4<Float>) {
        var pairs = [SIMD4<Float>]()
        pairs.reserveCapacity(count*2)
        for i in 0..<count {
            let p=point(i)
            let weight = min(1,max(0.15,p.w))
            pairs.append(SIMD4(p.x,p.z,-p.y,0))
            pairs.append(SIMD4<Float>(0.32,0.45,0.54,0.18)+SIMD4<Float>(0.16,0.16,0.17,0.37)*weight)
        }
        let total = pairs.count/2
        self.count = total
        attributes = pairs.withUnsafeBytes { Data($0) }
        indices = Array(0..<UInt16(total)).withUnsafeBytes { Data($0) }
    }
}

struct SpatialScene: UIViewRepresentable {
    @Environment(\.tripPiPSource) var tripPlayer
    let path: [Vector]
    let hud: Bool
    var inset = false
    var destination: Vector? = nil
    var memory: CloudSnapshot? = nil
    var statistics: OrbitMeter? = nil
    var following: Binding<Bool>? = nil
    var fitRequest: UInt64 = 0
    var singleFingerOrbits = false
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @Environment(\.scenePhase) var phase

    final class State: NSObject, UIGestureRecognizerDelegate {
        private let camera = SCNNode()
        private let grid = SCNNode()
        private let cloud = SCNNode()
        private let tube = SCNNode()
        private let guides = SCNNode()
        private let start = SCNNode()
        private let finish = SCNNode()
        private let halo = SCNNode()
        private let foot = SCNNode()
        private let waypoint = SCNNode()
        private var destination: Vector?
        private var installed: RouteMesh?
        private let tubeMaterial = State.material(.white)
        private let guideMaterial = State.material(UIColor(red:0.725,green:0.851,blue:0.91,alpha:1).withAlphaComponent(0.32))
        private let cloudMaterial = State.material(.white)
        private var requestedCloud: OrbitCloud.Key?
        private var installedCloud: OrbitCloud.Key?
        private var reviewFrame: UInt64?
        private weak var meter: OrbitMeter?
        private var pointCount = 0
        private var pending: ([Vector],Bool,CloudSnapshot?,OrbitViewport?)?
        private var latest: ([Vector],Bool,CloudSnapshot?,Int)?
        private var requestedView:OrbitViewport?
        private var installedView:OrbitViewport?
        private var lastPathView:OrbitViewport?
        private var follows:Binding<Bool>?
        private var followMode=false
        private var lastFit:UInt64=0
        private var pose=OrbitUserCamera()
        private var manualPose=false
        var singleFingerOrbits=false
        private var activePanTouches=0
        private var insetView=false
        private var animationRefresh=false
        private var last: ([Vector],Bool)?
        private let meshQueue = DispatchQueue(label:"com.raysec.orbit.mesh",qos:.userInitiated)
        private var working = false
        private weak var viewport: SCNView?
        private var needsFirstFrame = true
        private var attached = false
        private var visible = false
        private var active = false
        private var generation: UInt64 = 0

        private static func material(_ color: UIColor) -> SCNMaterial {
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            material.isDoubleSided = true
            return material
        }

        private func layer(_ geometry: SCNGeometry, color: UIColor, on node: SCNNode) {
            geometry.materials = [Self.material(color)]
            node.geometry = geometry
        }

        private func gridLayer(major: Bool) -> SCNNode {
            let node = SCNNode()
            var lines = [SCNVector3]()
            let divisions = OrbitUserCamera.halfGridDivisions
            for i in -divisions...divisions where (i%4==0) == major {
                let t = Float(i)/Float(divisions)
                lines.append(SCNVector3(t,0,-1))
                lines.append(SCNVector3(t,0,1))
                lines.append(SCNVector3(-1,0,t))
                lines.append(SCNVector3(1,0,t))
            }
            let edge = SCNGeometryElement(indices:lines.indices.map { Int32($0) },primitiveType:.line)
            let geometry = SCNGeometry(sources:[SCNGeometrySource(vertices:lines)],elements:[edge])
            layer(geometry,color:UIColor(red:0.52,green:0.66,blue:0.77,alpha:1).withAlphaComponent(major ? 0.44 : 0.15),on:node)
            return node
        }

        /// The native scene used by both SCNView and AVKit's actual trip
        /// video rendition. No window, UIKit host screenshot or camera session
        /// is created to produce media for the system player.
        func makeDisplayGraph(_ scene:SCNScene, inset:Bool) -> SCNNode {
            let size: CGFloat = inset ? 1.9 : 1
            cloud.renderingOrder = -1
            cloudMaterial.blendMode = .alpha
            cloudMaterial.transparency = 0.74
            cloudMaterial.writesToDepthBuffer = false
            grid.addChildNode(gridLayer(major:false))
            grid.addChildNode(gridLayer(major:true))
            layer(SCNSphere(radius:0.02*size),color:UIColor(Color.raySelection),on:start)
            layer(SCNSphere(radius:0.023*size),color:.white,on:finish)
            layer(SCNSphere(radius:0.041*size),color:UIColor(red:0.725,green:0.851,blue:0.91,alpha:1).withAlphaComponent(0.27),on:halo)
            layer(SCNTorus(ringRadius:0.041*size,pipeRadius:0.003*size),color:UIColor(red:0.725,green:0.851,blue:0.91,alpha:1),on:foot)
            layer(SCNTorus(ringRadius:0.044*size,pipeRadius:0.007*size),color:UIColor(Color.rayWarm),on:waypoint)
            waypoint.isHidden = true
            start.isHidden = true
            grid.position.y = -0.09
            foot.position.y = -0.085
            for node in [cloud,grid,guides,tube,start,finish,halo,foot,waypoint,camera] { scene.rootNode.addChildNode(node) }
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 42
            camera.camera?.automaticallyAdjustsZRange = false
            camera.camera?.zNear=Double(OrbitViewport.near); camera.camera?.zFar=Double(OrbitViewport.far)
            insetView=inset
            setCamera()
            return camera
        }
        func installInsetPacket(_ packet:TripInsetPacket) {
            install(packet.mesh,indices:packet.guideIndices)
            installCloud(OrbitCloud(packet.points),inset:true,pixelScale:CGFloat(packet.width)/476)
            for marker in [finish,halo,foot] { marker.isHidden=packet.path.isEmpty }
        }
        func mount(_ view: SCNView, inset: Bool) {
            attached = true
            viewport = view
            let scene = SCNScene()
            view.scene = scene
            view.pointOfView=makeDisplayGraph(scene,inset:inset)
            view.allowsCameraControl=false
            // Insets are passive; the full scene alone owns direct manipulation.
            guard !inset else { return }
            // One recognizer owns both pan modes. A second finger arriving
            // during a drag must not lose a race between two exclusive pans.
            let pan=UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
            pan.minimumNumberOfTouches=1; pan.maximumNumberOfTouches=2
            pan.delegate=self; view.addGestureRecognizer(pan)
            let pinch=UIPinchGestureRecognizer(target:self,action:#selector(zoom(_:)))
            let turn=UIRotationGestureRecognizer(target:self,action:#selector(twist(_:)))
            pinch.delegate=self; turn.delegate=self
            view.addGestureRecognizer(pinch); view.addGestureRecognizer(turn)
            view.isAccessibilityElement=true
            view.accessibilityIdentifier="orbit.viewport"
            view.accessibilityLabel=L("三维轨迹，蓝灰色起点，白色当前位置")
            view.accessibilityHint=L("单指平移或环绕，双指旋转，捏合缩放")
        }

        func gestureRecognizer(_ first:UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer)->Bool {
            guard let v=viewport,first.view === v,other.view === v,
                  first.delegate === self,other.delegate === self else {return false}
            // Pinch, twist and centroid drag have independent camera axes.
            return true
        }

        private func setCamera() {
            let b=pose.basis, eye=pose.eye
            SCNTransaction.begin()
            SCNTransaction.disableActions=true
            camera.simdTransform=simd_float4x4(columns:(SIMD4(b.right,0),SIMD4(b.up,0),SIMD4(b.back,0),SIMD4(eye,1)))
            SCNTransaction.commit()
        }
        func controls(_ binding:Binding<Bool>?, fitToken:UInt64) {
            follows=binding
            let next=binding?.wrappedValue ?? false
            let fit=fitToken != lastFit
            guard next != followMode || fit else { return }
            followMode=next; lastFit=fitToken
            if fit { manualPose=false; pose=OrbitUserCamera() }
            else if next { manualPose=false; pose.target=installed?.end ?? .zero }
            cameraChanged()
        }
        private func manual() {
            manualPose=true
            if followMode { followMode=false; follows?.wrappedValue=false }
        }
        @objc private func drag(_ pan:UIPanGestureRecognizer) {
            guard let v=viewport else {return}
            if pan.state == .cancelled || pan.state == .failed {activePanTouches=0;return}
            guard pan.state == .began || pan.state == .changed || pan.state == .ended else {return}
            let touches=pan.numberOfTouches>0 ? pan.numberOfTouches : activePanTouches
            let d=pan.translation(in:v); pan.setTranslation(.zero,in:v)
            let switched=activePanTouches != 0 && touches != activePanTouches
            activePanTouches = pan.state == .ended ? 0 : touches
            // Avoid jumping when UIKit changes the centroid on a finger change.
            guard !switched,touches>0,d != .zero else {return}
            manual()
            let side=Float(min(v.bounds.width,v.bounds.height))
            if touches>=2 || singleFingerOrbits {
                pose.orbit(dx:Float(d.x),dy:Float(d.y),shortSide:side)
            } else {
                pose.pan(dx:Float(d.x),dy:Float(d.y),shortSide:side)
            }
            cameraChanged()
        }
        @objc private func zoom(_ pinch:UIPinchGestureRecognizer) {
            guard pinch.state == .began || pinch.state == .changed || pinch.state == .ended else {return}
            let delta=Float(pinch.scale); pinch.scale=1
            guard delta.isFinite,delta>0,delta != 1 else {return}
            manual(); pose.zoom(delta); cameraChanged()
        }
        @objc private func twist(_ turn:UIRotationGestureRecognizer) {
            guard turn.state == .began || turn.state == .changed || turn.state == .ended else {return}
            let delta=Float(turn.rotation); turn.rotation=0
            guard delta.isFinite,delta != 0 else {return}
            manual(); pose.twist(delta); cameraChanged()
        }
        private func cameraChanged() {
            setCamera(); viewport?.setNeedsDisplay()
            guard !animationRefresh else { return }
            animationRefresh=true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }; self.animationRefresh=false
                guard let (path,inset,memory,limit)=self.latest else { return }
                self.submit(path,inset:inset,foreground:self.active,goal:self.destination,memory:memory,limit:limit)
            }
        }
        private func cameraView() -> OrbitViewport? {
            guard let v=viewport, v.bounds.width>0,v.bounds.height>0 else { return nil }
            let scale=v.contentScaleFactor
            let w=max(1,min(8192,Int((v.bounds.width*scale).rounded())))
            let h=max(1,min(8192,Int((v.bounds.height*scale).rounded())))
            let aspect=Float(w)/Float(h), f=tan(21*Float.pi/180)
            let t=camera.simdWorldTransform
            func xyz(_ p:SIMD4<Float>)->SIMD3<Float>{ SIMD3(p.x,p.y,p.z) }
            return OrbitViewport(eye:xyz(t.columns.3),right:xyz(t.columns.0),up:xyz(t.columns.1),
                     back:xyz(t.columns.2),tanX:f*max(1,aspect),tanY:f*max(1,1/aspect),width:w,height:h)
        }
        func fit(_ size: CGSize) {
            guard size.width>0,size.height>0,let lens=camera.camera else { return }
            let axis: SCNCameraProjectionDirection = size.height>size.width ? .horizontal : .vertical
            lens.projectionDirection=axis; lens.fieldOfView=42
            if requestedView != cameraView() { cameraChanged() }
        }

        func detach() {
            viewport?.rendersContinuously = false
            viewport = nil
            attached = false
            generation &+= 1
            pending = nil
            clearCloud()
            last = nil; latest=nil; requestedView=nil; installedView=nil; lastPathView=nil
            installed = nil
            meter?.setMesh(triangles:0,scale:nil)
            meter = nil
        }

        func setMeter(_ value: OrbitMeter?) {
            guard meter !== value else { return }
            meter = value
            value?.setMesh(triangles:(installed?.faces.count ?? 0)/12,scale:installed?.scale)
            value?.setPoints(pointCount)
        }

        func setVisible(_ value: Bool) {
            if visible == value { return }
            visible = value
            generation &+= 1
            if visible {
                viewport?.setNeedsDisplay()
                // Attaching a window is not guaranteed to produce a SwiftUI
                // update. Re-submit the most recent source with fresh bounds.
                if let (path,inset,memory,limit) = latest {
                    submit(path,inset:inset,foreground:active,goal:destination,memory:memory,limit:limit)
                }
            } else {
                viewport?.rendersContinuously = false
                needsFirstFrame = true
                pending = nil
                clearCloud()
            }
        }

        private func clearCloud() {
            if requestedCloud != nil { generation &+= 1 }
            requestedCloud = nil
            installedCloud = nil; installedView=nil
            if pointCount != 0 {
                pointCount = 0
                meter?.setPoints(0)
            }
            if cloud.geometry != nil {
                cloud.geometry = nil
                viewport?.setNeedsDisplay()
            }
        }

        private func updateWaypoint() {
            let point = destination.flatMap { installed?.project($0) }
            waypoint.isHidden = point == nil
            if let point { waypoint.simdPosition = point }
        }

        func submit(_ path: [Vector], inset: Bool, foreground: Bool, goal: Vector?,
                    memory: CloudSnapshot?, limit: Int) {
            latest=(path,inset,memory,limit)
            // A previous mesh job may finish after a verified basis change. Never
            // fit old scene coordinates to the new route/grid, even for one frame.
            // Ordinary camera snapshots stay in the same basis and keep their cache.
            if reviewFrame != memory?.reviewFrame {
                reviewFrame=memory?.reviewFrame
                generation &+= 1
                clearCloud()
            }
            if destination != goal {
                destination = goal
                updateWaypoint()
                viewport?.setNeedsDisplay()
            }
            if foreground != active {
                active = foreground
                generation &+= 1
            }
            guard active else {
                pending = nil
                clearCloud()
                viewport?.rendersContinuously = false
                needsFirstFrame = true
                return
            }
            if let memory, !memory.points.isEmpty {
                requestedCloud = OrbitCloud.Key(revision:memory.revision,count:memory.points.count,limit:limit)
            } else { clearCloud() }
            requestedView=cameraView()
            pending=(path,inset,memory,requestedView)
            if !working { next() }
        }

        private func next() {
            guard attached,visible,active,let (path,inset,memory,view) = pending else { working = false; return }
            working = true
            pending = nil
            let token = generation
            let prior = last
            let key = requestedCloud
            let priorView=lastPathView
            let previousMesh=installed
            let snapshot = key==installedCloud && view==installedView && prior?.0==path ? nil : memory
            meshQueue.async { [weak self] in
                let changed = prior?.1 != inset || prior?.0 != path || view != priorView
                let mesh = changed ? RouteMesh.build(path,inset:inset,viewport:view) : nil
                let count = (mesh?.guides.count ?? 0)/16
                let indices = Array(0..<UInt32(count)).withUnsafeBytes { Data($0) }
                let points:OrbitCloud? = snapshot.flatMap { c in
                    guard let view,let fit=mesh ?? previousMesh else { return nil }
                    let chosen=SceneDisplayLOD.select(c,center:fit.center,scale:fit.scale,view:view,limit:key?.limit ?? 0)
                    return OrbitCloud(c,selected:chosen.indices)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.attached else { return }
                    guard self.generation == token, self.visible, self.active, view == self.requestedView else {
                        self.next()
                        return
                    }
                    if let mesh {
                        self.install(mesh,indices:indices)
                        self.last = (path,inset); self.lastPathView=view
                        if self.followMode, mesh.end != self.pose.target {
                            self.pose.target=mesh.end; self.cameraChanged()
                        } else if self.manualPose,let priorMesh=previousMesh,
                                  priorMesh.center != mesh.center || priorMesh.scale != mesh.scale {
                            self.pose.rebase(from:priorMesh.center,scale:priorMesh.scale,to:mesh.center,scale:mesh.scale)
                            self.cameraChanged()
                        }
                    }
                    let current = key == self.requestedCloud
                    if let points, current {
                        self.installCloud(points,inset:inset)
                        self.installedCloud = key; self.installedView=view
                    }
                    if mesh != nil || (points != nil && current) {
                        self.redraw(hasRoute:self.installed?.hasRoute == true || self.pointCount>0)
                    }
                    self.next()
                }
            }
        }

        private func redraw(hasRoute: Bool) {
            guard let viewport, visible, active else { return }
            viewport.setNeedsDisplay()
            guard needsFirstFrame, hasRoute,(viewport as? RouteSceneView)?.consumesPrimaryFrames != true else { return }
            needsFirstFrame = false
            viewport.rendersContinuously = true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak viewport] in
                viewport?.rendersContinuously = false
                viewport?.setNeedsDisplay()
            }
        }

        private func positions(_ data: Data) -> SCNGeometrySource {
            SCNGeometrySource(data:data,semantic:.vertex,vectorCount:data.count/16,
                              usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,
                              dataOffset:0,dataStride:16)
        }

        private func installCloud(_ points: OrbitCloud, inset: Bool, pixelScale:CGFloat=1) {
            pointCount = points.count
            meter?.setPoints(pointCount)
            guard points.count>0 else { cloud.geometry = nil; return }
            let xyz = SCNGeometrySource(data:points.attributes,semantic:.vertex,vectorCount:points.count,
                                        usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,
                                        dataOffset:0,dataStride:32)
            let rgba = SCNGeometrySource(data:points.attributes,semantic:.color,vectorCount:points.count,
                                         usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,
                                         dataOffset:16,dataStride:32)
            let dots = SCNGeometryElement(data:points.indices,primitiveType:.point,
                                          primitiveCount:points.count,bytesPerIndex:2)
            dots.pointSize = 0.028
            dots.minimumPointScreenSpaceRadius = inset ? 0.9*pixelScale : 1.2
            dots.maximumPointScreenSpaceRadius = inset ? 1.6*pixelScale : 2.5
            let geometry = SCNGeometry(sources:[xyz,rgba],elements:[dots])
            geometry.materials = [cloudMaterial]
            cloud.geometry = geometry
        }

        private func install(_ mesh: RouteMesh, indices: Data) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
            installed = mesh
            meter?.setMesh(triangles:mesh.faces.count/12,scale:mesh.scale)
            let offset = mesh.center * (-mesh.scale)
            cloud.simdScale = SIMD3(repeating:Float(mesh.scale))
            cloud.simdPosition = SIMD3(Float(offset.x),Float(offset.z),Float(-offset.y))
            updateWaypoint()
            grid.position.y = mesh.floor
            start.isHidden = !mesh.hasRoute
            start.simdPosition = mesh.start
            finish.simdPosition = mesh.end
            halo.simdPosition = mesh.end
            foot.simdPosition = SIMD3(mesh.end.x,mesh.floor+0.006,mesh.end.z)
            guard mesh.hasRoute,!mesh.faces.isEmpty else { tube.geometry = nil; guides.geometry = nil; return }
            let tint = SCNGeometrySource(data:mesh.colors,semantic:.color,vectorCount:mesh.colors.count/16,
                                         usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,
                                         dataOffset:0,dataStride:16)
            let faces = SCNGeometryElement(data:mesh.faces,primitiveType:.triangles,
                                           primitiveCount:mesh.faces.count/12,bytesPerIndex:4)
            let geometry = SCNGeometry(sources:[positions(mesh.vertices),tint],elements:[faces])
            geometry.materials = [tubeMaterial]
            tube.geometry = geometry
            let count = mesh.guides.count/16
            let edges = SCNGeometryElement(data:indices,primitiveType:.line,primitiveCount:count/2,bytesPerIndex:4)
            let footprint = SCNGeometry(sources:[positions(mesh.guides)],elements:[edges])
            footprint.materials = [guideMaterial]
            guides.geometry = footprint
        }
    }

    private final class RouteSceneView: SCNView, TripPrimaryPresentationOwner {
        weak var state: State?
        private var video:TripOrbitVideo?
        private weak var source:TripPiPPlayer?
        func setPrimary(_ sink:TripPiPPlayer?) {
            if source !== sink || (sink?.wantsSource != true && video != nil) {
                let old=video;video=nil;source=nil;old?.restore()
            }
            source=sink
            guard let sink,sink.wantsSource,window?.windowScene?.activationState == .foregroundActive else {return}
            if video==nil {
                let bridge=TripOrbitVideo(view:self,sink:sink);video=bridge
                bridge?.onFailure={ [weak self] in self?.restoreDirectRendering() }
                bridge?.draw()
            }
        }
        private func restoreDirectRendering() {
            let old=video;video=nil;old?.restore();super.setNeedsDisplay()
        }
        func tripMediaWasRemoved() { restoreDirectRendering() }
        var consumesPrimaryFrames:Bool { video?.presenting==true }
        var renderedPointOfView: SCNNode? {
            if let video,video.presenting { return video.rendererPointOfView }
            return pointOfView
        }
        #if DEBUG && targetEnvironment(simulator)
        private static let auditsOrbitCamera = ProcessInfo.processInfo.arguments.contains("--audit-orbit-camera")

        // Resolve the active renderer on each query. During mount the graph
        // configures its camera before SCNView receives the returned node.
        // Likewise the PiP bridge can change which renderer owns the scene
        // without a new gesture or pose change. Never emit a cached or
        // requested pose when there is no installed point of view.
        override var accessibilityValue: String? {
            get {
                guard Self.auditsOrbitCamera, accessibilityIdentifier == "orbit.viewport" else {
                    return super.accessibilityValue
                }
                guard let pov = renderedPointOfView, pov.camera != nil else { return nil }
                let m = pov.simdWorldTransform
                let components = [m.columns.3.x, m.columns.3.y, m.columns.3.z,
                                  m.columns.2.x, m.columns.2.y, m.columns.2.z,
                                  m.columns.0.x, m.columns.0.y, m.columns.0.z]
                guard components.allSatisfy({ $0.isFinite }) else { return nil }
                return components.map { String($0) }.joined(separator: ";")
            }
            set { super.accessibilityValue = newValue }
        }
        #endif
        override func setNeedsDisplay() {
            video?.draw()
            if !consumesPrimaryFrames {super.setNeedsDisplay()}
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            state?.setVisible(window != nil)
            setPrimary(source)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            state?.fit(bounds.size)
            source?.layoutPrimary(on:self)
            if window != nil { setNeedsDisplay() }
        }
    }

    func makeCoordinator() -> State { State() }

    func makeUIView(context: Context) -> SCNView {
        let view = RouteSceneView(frame:.zero,options:nil)
        view.state = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = true
        view.antialiasingMode = inset ? .none : .multisampling4X
        view.rendersContinuously = false
        view.preferredFramesPerSecond = inset ? 30 : 60
        context.coordinator.mount(view,inset:inset)
        return view
    }

    // SCNView has no useful SwiftUI ideal size: never let a previous full
    // screen drawable reclaim the measured HUD/footer space on rotation.
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:SCNView,context:Context)->CGSize? {
        guard let w=proposal.width,let h=proposal.height,w.isFinite,h.isFinite else {return nil}
        return CGSize(width:max(0,w),height:max(0,h))
    }

    func updateUIView(_ view: SCNView,context:Context) {
        (view as? RouteSceneView)?.setPrimary(inset ? nil : tripPlayer)
        configureHUD(view.layer,enabled:nativeHUD && !inset)
        view.delegate = hud ? statistics : nil
        context.coordinator.setMeter(statistics)
        context.coordinator.singleFingerOrbits=singleFingerOrbits
        context.coordinator.controls(following,fitToken:fitRequest)
        view.isPlaying = false
        let info = ProcessInfo.processInfo
        let hot = info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let limited = info.isLowPowerModeEnabled || info.thermalState == .fair
        let rate = hot ? 15 : (limited || inset ? 30 : 60)
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
        let budget = inset ? (hot ? 2_500 : limited ? 6_000 : 12_000)
                           : (hot ? 8_000 : limited ? 24_000 : 52_000)
        context.coordinator.submit(path,inset:inset,foreground:phase == .active,goal:destination,
                                   memory:memory,limit:budget)
    }

    static func dismantleUIView(_ view: SCNView,coordinator:State) {
        (view as? RouteSceneView)?.setPrimary(nil)
        view.delegate = nil
        coordinator.detach()
        view.scene = nil
    }
}
