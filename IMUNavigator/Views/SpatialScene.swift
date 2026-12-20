import SwiftUI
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

struct CameraFeed: UIViewRepresentable {
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @Environment(\.scenePhase) var phase
    let session: ARSession
    let engine: SensorFusionEngine
    var revision: UInt64 = 0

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
        view.isUserInteractionEnabled = false
        view.backgroundColor = .black
        view.renderer = context.coordinator
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ view: Surface,context:Context) {
        configureHUD(view.layer,enabled:nativeHUD)
        let renderer = context.coordinator
        renderer.active = phase == .active
        renderer.refresh()
        let trail = renderer.trail
        trail.origin = engine.worldOrigin
        trail.worldYaw = engine.worldYaw
        trail.lastTime = engine.visualTimestamp
        trail.destination = engine.localization.target
        if revision == 0 || renderer.revision != revision {
            renderer.revision = revision
            trail.points = engine.trace
        }
    }

    static func dismantleUIView(_ view: Surface,coordinator:Renderer) {
        view.renderer = nil
        coordinator.stop()
    }

    final class Renderer: NSObject {
        let trail = WorldTrail()
        private let session: ARSession
        private weak var view: Surface?
        private var worker: CameraFrameQueue?
        private var link: CADisplayLink?
        private var maxPixels: CGFloat = 1600
        private var lastStamp = -Double.infinity
        private var orientation: UIInterfaceOrientation?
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
            link?.invalidate()
            link = nil
            invalidate()
            worker = nil
            view = nil
        }

        private func invalidate() {
            worker?.cancel()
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
            let screen = view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
            if layer.drawableSize != size || orientation != screen {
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
            let imageOrientation: CGImagePropertyOrientation
            switch screen {
            case .landscapeLeft: imageOrientation = .down
            case .landscapeRight: imageOrientation = .up
            case .portraitUpsideDown: imageOrientation = .left
            default: imageOrientation = .right
            }
            let projection = trail.snapshot(frame,size:view.bounds.size,orientation:screen)
            let packet = CameraPacket(pixels:frame.capturedImage,orientation:imageOrientation,
                                      projection:projection,timestamp:frame.timestamp) { [weak self] result in
                guard let self,self.active,self.view?.window != nil else { return }
                self.trail.display(self.trail.origin == nil ? nil : result)
            }
            worker.submit(packet)
        }
    }
}

struct SpatialScene: UIViewRepresentable {
    let path: [Vector]
    let hud: Bool
    var inset = false
    var destination: Vector? = nil
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @Environment(\.scenePhase) var phase

    final class State {
        private let camera = SCNNode()
        private let grid = SCNNode()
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
        private var pending: ([Vector],Bool)?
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
            for i in -16...16 where (i%4==0) == major {
                let t = Float(i)/16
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

        func mount(_ view: SCNView, inset: Bool) {
            attached = true
            viewport = view
            let scene = SCNScene()
            view.scene = scene
            let size: CGFloat = inset ? 1.9 : 1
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
            for node in [grid,guides,tube,start,finish,halo,foot,waypoint,camera] { scene.rootNode.addChildNode(node) }
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 42
            camera.camera?.automaticallyAdjustsZRange = true
            camera.position = SCNVector3(1.6,1.44,2.12)
            camera.look(at:SCNVector3Zero)
            view.pointOfView = camera
            view.allowsCameraControl = true
            view.defaultCameraController.target = SCNVector3Zero
            view.defaultCameraController.interactionMode = .orbitTurntable
            view.accessibilityLabel = L("三维轨迹，蓝灰色起点，白色当前位置")
        }

        func fit(_ size: CGSize) {
            guard size.width>0, size.height>0, let lens = camera.camera else { return }
            let axis: SCNCameraProjectionDirection = size.height>size.width ? .horizontal : .vertical
            if lens.projectionDirection != axis {
                lens.projectionDirection = axis
                lens.fieldOfView = 42
            }
        }

        func detach() {
            viewport?.rendersContinuously = false
            viewport = nil
            attached = false
            generation &+= 1
            pending = nil
            last = nil
            installed = nil
        }

        func setVisible(_ value: Bool) {
            if visible == value { return }
            visible = value
            generation &+= 1
            if visible {
                viewport?.setNeedsDisplay()
                if !working { next() }
            } else {
                viewport?.rendersContinuously = false
                needsFirstFrame = true
            }
        }

        private func updateWaypoint() {
            let point = destination.flatMap { installed?.project($0) }
            waypoint.isHidden = point == nil
            if let point { waypoint.simdPosition = point }
        }

        func submit(_ path: [Vector], inset: Bool, foreground: Bool, goal: Vector?) {
            if destination != goal {
                destination = goal
                updateWaypoint()
                viewport?.setNeedsDisplay()
            }
            if foreground != active {
                active = foreground
                generation &+= 1
            }
            pending = (path,inset)
            if !working { next() }
        }

        private func next() {
            guard attached,visible,active,let (path,inset) = pending else { working = false; return }
            working = true
            pending = nil
            let token = generation
            let prior = last
            meshQueue.async { [weak self] in
                let changed = prior?.1 != inset || prior?.0 != path
                let mesh = changed ? RouteMesh.build(path,inset:inset) : nil
                let count = (mesh?.guides.count ?? 0)/16
                let indices = Array(0..<UInt32(count)).withUnsafeBytes { Data($0) }
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.attached else { return }
                    if self.generation != token {
                        if self.pending == nil { self.pending = (path,inset) }
                    } else if let mesh {
                        self.install(mesh,indices:indices)
                        self.last = (path,inset)
                        self.redraw(hasRoute:mesh.hasRoute)
                    }
                    self.next()
                }
            }
        }

        private func redraw(hasRoute: Bool) {
            guard let viewport, visible, active else { return }
            viewport.setNeedsDisplay()
            guard needsFirstFrame, hasRoute else { return }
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

        private func install(_ mesh: RouteMesh, indices: Data) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
            installed = mesh
            updateWaypoint()
            grid.position.y = mesh.floor
            start.isHidden = !mesh.hasRoute
            start.simdPosition = mesh.start
            finish.simdPosition = mesh.end
            halo.simdPosition = mesh.end
            foot.simdPosition = SIMD3(mesh.end.x,mesh.floor+0.006,mesh.end.z)
            guard mesh.hasRoute else { tube.geometry = nil; guides.geometry = nil; return }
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

    private final class RouteSceneView: SCNView {
        weak var state: State?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            state?.setVisible(window != nil)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            state?.fit(bounds.size)
            if window != nil { setNeedsDisplay() }
        }
    }

    func makeCoordinator() -> State { State() }

    func makeUIView(context: Context) -> SCNView {
        let view = RouteSceneView(frame:.zero,options:nil)
        view.state = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = inset ? .none : .multisampling4X
        view.rendersContinuously = false
        view.preferredFramesPerSecond = inset ? 30 : 60
        context.coordinator.mount(view,inset:inset)
        return view
    }

    func updateUIView(_ view: SCNView,context:Context) {
        configureHUD(view.layer,enabled:nativeHUD && !inset)
        view.showsStatistics = hud
        view.isPlaying = false
        let info = ProcessInfo.processInfo
        let hot = info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let limited = info.isLowPowerModeEnabled || info.thermalState == .fair
        let rate = hot ? 15 : (limited || inset ? 30 : 60)
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
        context.coordinator.submit(path,inset:inset,foreground:phase == .active,goal:destination)
    }

    static func dismantleUIView(_ view: SCNView,coordinator:State) {
        coordinator.detach()
        view.scene = nil
    }
}
