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
            let prefix = engine.priorTrace.count
            var breaks = Set<Int>()
            if prefix > 0 { breaks.insert(prefix) }
            for (index,point) in engine.renderPoints.enumerated() where (point.gapSeconds ?? 0)>0 {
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

private nonisolated struct OrbitCloud: Sendable {
    struct Key: Equatable, Sendable {
        let revision: UInt64
        let count: Int
        let limit: Int
    }

    let attributes: Data
    let indices: Data
    let count: Int

    init(_ points: [SIMD4<Float>], limit: Int) {
        let n = min(points.count,max(0,min(limit,Int(UInt16.max))))
        var pairs = [SIMD4<Float>]()
        pairs.reserveCapacity(n*2)
        for i in 0..<n {
            // Stratified sampling avoids stripes on a regular depth lattice.
            let low = i*points.count/n
            let high = (i+1)*points.count/n
            let seed = (UInt32(i) &* 0x9e37_79b9) >> 16
            let p = points[low+Int(seed)%(high-low)]
            guard p.w.isFinite, length_squared(SIMD3(p.x,p.y,p.z))<1e20 else { continue }
            let weight = min(1,max(0.15,p.w))
            pairs.append(SIMD4(p.x,p.z,-p.y,0))
            pairs.append(SIMD4<Float>(0.32,0.45,0.54,0.18)+SIMD4<Float>(0.16,0.16,0.17,0.37)*weight)
        }
        let total = pairs.count/2
        count = total
        attributes = pairs.withUnsafeBytes { Data($0) }
        indices = Array(0..<UInt16(total)).withUnsafeBytes { Data($0) }
    }
}

struct SpatialScene: UIViewRepresentable {
    let path: [Vector]
    let hud: Bool
    var inset = false
    var destination: Vector? = nil
    var memory: CloudSnapshot? = nil
    var statistics: OrbitMeter? = nil
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    @Environment(\.scenePhase) var phase

    final class State {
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
        private weak var meter: OrbitMeter?
        private var pointCount = 0
        private var pending: ([Vector],Bool,CloudSnapshot?)?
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
            clearCloud()
            last = nil
            installed = nil
            meter?.setTriangles(0)
            meter = nil
        }

        func setMeter(_ value: OrbitMeter?) {
            guard meter !== value else { return }
            meter = value
            value?.setTriangles((installed?.faces.count ?? 0)/12)
            value?.setPoints(pointCount)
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
                pending = nil
                clearCloud()
            }
        }

        private func clearCloud() {
            if requestedCloud != nil { generation &+= 1 }
            requestedCloud = nil
            installedCloud = nil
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
            pending = (path,inset,requestedCloud == installedCloud ? nil : memory)
            if !working { next() }
        }

        private func next() {
            guard attached,visible,active,let (path,inset,memory) = pending else { working = false; return }
            working = true
            pending = nil
            let token = generation
            let prior = last
            let key = requestedCloud
            let snapshot = key == installedCloud ? nil : memory
            meshQueue.async { [weak self] in
                let changed = prior?.1 != inset || prior?.0 != path
                let mesh = changed ? RouteMesh.build(path,inset:inset) : nil
                let count = (mesh?.guides.count ?? 0)/16
                let indices = Array(0..<UInt32(count)).withUnsafeBytes { Data($0) }
                let points = snapshot.map { OrbitCloud($0.points,limit:key?.limit ?? 0) }
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.attached else { return }
                    guard self.generation == token, self.visible, self.active else {
                        self.next()
                        return
                    }
                    if let mesh {
                        self.install(mesh,indices:indices)
                        self.last = (path,inset)
                    }
                    let current = key == self.requestedCloud
                    if let points, current {
                        self.installCloud(points,inset:inset)
                        self.installedCloud = key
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

        private func installCloud(_ points: OrbitCloud, inset: Bool) {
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
            dots.minimumPointScreenSpaceRadius = inset ? 0.9 : 1.2
            dots.maximumPointScreenSpaceRadius = inset ? 1.6 : 2.5
            let geometry = SCNGeometry(sources:[xyz,rgba],elements:[dots])
            geometry.materials = [cloudMaterial]
            cloud.geometry = geometry
        }

        private func install(_ mesh: RouteMesh, indices: Data) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
            installed = mesh
            meter?.setTriangles(mesh.faces.count/12)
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
        view.delegate = statistics
        context.coordinator.setMeter(statistics)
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
        view.delegate = nil
        coordinator.detach()
        view.scene = nil
    }
}
