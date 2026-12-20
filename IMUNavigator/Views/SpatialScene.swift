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

    func makeCoordinator() -> Renderer { Renderer(session) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame:.zero,device:context.coordinator.device)
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        context.coordinator.trail.attach(to:view)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView,context:Context) {
        configureHUD(view.layer,enabled:nativeHUD)
        let paused = phase != .active
        if view.isPaused != paused { view.isPaused = paused }
        let rate = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? 15 : 30
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
        let renderer = context.coordinator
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
    static func dismantleUIView(_ view: MTKView,coordinator:Renderer) { view.isPaused = true; view.delegate = nil }

    final class Renderer: NSObject, MTKViewDelegate {
        let trail = WorldTrail()
        let device = MTLCreateSystemDefaultDevice()
        lazy var queue = device?.makeCommandQueue()
        lazy var ci = device.map { CIContext(mtlDevice:$0,options:[.cacheIntermediates:false]) }
        let session: ARSession
        var revision: UInt64?
        private let capacity = DispatchSemaphore(value:2)
        private let rgb = CGColorSpaceCreateDeviceRGB()
        init(_ session: ARSession) { self.session = session }
        func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            guard view.window != nil, capacity.wait(timeout:.now()) == .success else { return }
            var sent = false
            defer { if !sent { capacity.signal() } }
            guard let frame = session.currentFrame, let drawable = view.currentDrawable,
                  let command = queue?.makeCommandBuffer(), let ci else { return }
            let orientation: CGImagePropertyOrientation
            let screen = view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
            trail.render(frame,view:view,orientation:screen)
            switch screen {
            case .landscapeLeft: orientation = .down
            case .landscapeRight: orientation = .up
            case .portraitUpsideDown: orientation = .left
            default: orientation = .right
            }
            let image = CIImage(cvPixelBuffer:frame.capturedImage).oriented(orientation)
            let size = view.drawableSize
            let scale = max(size.width/image.extent.width,size.height/image.extent.height)
            let scaled = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            let crop = CGRect(x:scaled.extent.midX-size.width/2,y:scaled.extent.midY-size.height/2,width:size.width,height:size.height)
            ci.render(scaled,to:drawable.texture,commandBuffer:command,bounds:crop,colorSpace:rgb)
            command.present(drawable)
            let gate = capacity
            command.addCompletedHandler { _ in gate.signal() }
            sent = true
            command.commit()
        }
    }
}

struct SpatialScene: UIViewRepresentable {
    let path: [Vector]
    let hud: Bool
    var inset = false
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
        private let tubeMaterial = State.material(.white)
        private let guideMaterial = State.material(UIColor.systemMint.withAlphaComponent(0.32))
        private var pending: ([Vector],Bool)?
        private var last: ([Vector],Bool)?
        private var working = false
        private var attached = false
        private var lineIndices = Data()
        private var lineCapacity = 0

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
            layer(geometry,color:UIColor.systemTeal.withAlphaComponent(major ? 0.44 : 0.15),on:node)
            return node
        }

        func mount(_ view: SCNView, inset: Bool) {
            attached = true
            let scene = SCNScene()
            view.scene = scene
            let size: CGFloat = inset ? 1.9 : 1
            grid.addChildNode(gridLayer(major:false))
            grid.addChildNode(gridLayer(major:true))
            layer(SCNSphere(radius:0.02*size),color:.systemOrange,on:start)
            layer(SCNSphere(radius:0.023*size),color:.white,on:finish)
            layer(SCNSphere(radius:0.041*size),color:UIColor.systemMint.withAlphaComponent(0.27),on:halo)
            layer(SCNTorus(ringRadius:0.041*size,pipeRadius:0.003*size),color:.systemMint,on:foot)
            start.isHidden = true
            grid.position.y = -0.09
            foot.position.y = -0.085
            for node in [grid,guides,tube,start,finish,halo,foot,camera] { scene.rootNode.addChildNode(node) }
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 42
            camera.camera?.automaticallyAdjustsZRange = true
            camera.position = SCNVector3(1.6,1.44,2.12)
            camera.look(at:SCNVector3Zero)
            view.pointOfView = camera
            view.allowsCameraControl = true
            view.defaultCameraController.target = SCNVector3Zero
            view.defaultCameraController.interactionMode = .orbitTurntable
            view.accessibilityLabel = "三维轨迹，橙色起点，白色当前位置"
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
            attached = false
            pending = nil
            last = nil
        }

        func submit(_ path: [Vector], inset: Bool) {
            if let last, last.1 == inset, last.0 == path { return }
            last = (path,inset)
            pending = (path,inset)
            if !working { next() }
        }

        private func next() {
            guard attached, let (path,inset) = pending else { working = false; return }
            working = true
            pending = nil
            Task { @MainActor [weak self] in
                let mesh = await Task.detached(priority:.userInitiated) {
                    RouteMesh.build(path,inset:inset)
                }.value
                guard let self, self.attached else { return }
                if self.pending == nil { self.install(mesh) }
                self.next()
            }
        }

        private func positions(_ data: Data) -> SCNGeometrySource {
            SCNGeometrySource(data:data,semantic:.vertex,vectorCount:data.count/16,
                              usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,
                              dataOffset:0,dataStride:16)
        }

        private func install(_ mesh: RouteMesh) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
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
            if count>lineCapacity {
                lineCapacity = max(count,lineCapacity*2)
                lineIndices = Array(0..<UInt32(lineCapacity)).withUnsafeBytes { Data($0) }
            }
            let edges = SCNGeometryElement(data:lineIndices,primitiveType:.line,primitiveCount:count/2,bytesPerIndex:4)
            let footprint = SCNGeometry(sources:[positions(mesh.guides)],elements:[edges])
            footprint.materials = [guideMaterial]
            guides.geometry = footprint
        }
    }

    private final class RouteSceneView: SCNView {
        weak var state: State?
        override func layoutSubviews() {
            super.layoutSubviews()
            state?.fit(bounds.size)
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
        if phase == .active { context.coordinator.submit(path,inset:inset) }
    }

    static func dismantleUIView(_ view: SCNView,coordinator:State) {
        coordinator.detach()
        view.scene = nil
    }
}
