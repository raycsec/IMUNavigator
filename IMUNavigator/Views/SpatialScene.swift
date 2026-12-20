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
    let session: ARSession
    let engine: SensorFusionEngine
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
        let trail = context.coordinator.trail
        trail.origin = engine.worldOrigin
        trail.lastTime = engine.visualTimestamp
        trail.points = engine.trace
        trail.destination = engine.localization.target
    }
    static func dismantleUIView(_ view: MTKView,coordinator:Renderer) { view.isPaused = true; view.delegate = nil }

    final class Renderer: NSObject, MTKViewDelegate {
        let trail = WorldTrail()
        let device = MTLCreateSystemDefaultDevice()
        lazy var queue = device?.makeCommandQueue()
        lazy var ci = device.map { CIContext(mtlDevice:$0,options:[.cacheIntermediates:false]) }
        let session: ARSession
        init(_ session: ARSession) { self.session = session }
        func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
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
            ci.render(scaled,to:drawable.texture,commandBuffer:command,bounds:crop,colorSpace:CGColorSpaceCreateDeviceRGB())
            command.present(drawable)
            command.commit()
        }
    }
}

struct SpatialScene: UIViewRepresentable {
    let path: [Vector]
    let hud: Bool
    var inset = false
    @AppStorage("MetalForceHudEnabled") var nativeHUD = ProcessInfo.processInfo.environment["MTL_HUD_ENABLED"] == "1"
    final class State {
        let camera = SCNNode()
        let root = SCNNode()
        var last: Vector?
        var count = -1
    }
    func makeCoordinator() -> State { State() }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame:.zero,options:nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        let scene = SCNScene()
        view.scene = scene
        let state = context.coordinator
        scene.rootNode.addChildNode(state.root)
        state.camera.camera = SCNCamera()
        state.camera.camera?.automaticallyAdjustsZRange = true
        state.camera.position = SCNVector3(1.45,1.2,1.75)
        state.camera.look(at:SCNVector3Zero)
        scene.rootNode.addChildNode(state.camera)
        view.pointOfView = state.camera
        view.allowsCameraControl = true
        view.defaultCameraController.target = SCNVector3Zero
        view.defaultCameraController.interactionMode = .orbitTurntable
        return view
    }
    func updateUIView(_ view: SCNView,context:Context) {
        configureHUD(view.layer,enabled:nativeHUD && !inset)
        view.showsStatistics = hud
        let state = context.coordinator
        guard state.last != path.last || state.count != path.count else { return }
        state.last = path.last
        state.count = path.count
        let root = state.root
        root.childNodes.forEach { $0.removeFromParentNode() }
        var low = path.first ?? .zero
        var high = low
        for point in path {
            low = simd_min(low,point)
            high = simd_max(high,point)
        }
        let center = (low+high)*0.5
        let span = max(1.5,path.reduce(0.0) { max($0,length($1-center)) }) * (inset ? 1.1 : 1.65)
        let pts = path.map { p -> SIMD3<Float> in
            let v = (p-center)/span
            return SIMD3<Float>(Float(v.x),Float(v.z),Float(-v.y))
        }
        func add(_ geometry: SCNGeometry,_ color: UIColor) -> SCNNode {
            let node = SCNNode(geometry:geometry)
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            material.isDoubleSided = true
            geometry.materials = [material]
            root.addChildNode(node)
            return node
        }
        var grid = [SCNVector3]()
        let floor = (pts.map(\.y).min() ?? 0)-0.035
        for i in -10...10 {
            let t = Float(i)/10
            grid += [SCNVector3(t,floor,-1),SCNVector3(t,floor,1),SCNVector3(-1,floor,t),SCNVector3(1,floor,t)]
        }
        let lines = SCNGeometryElement(indices:(0..<grid.count).map { Int32($0) },primitiveType:.line)
        _ = add(SCNGeometry(sources:[SCNGeometrySource(vertices:grid)],elements:[lines]),UIColor.systemTeal.withAlphaComponent(0.32))
        var vertices = [SCNVector3]()
        var indices = [Int32]()
        for (a,b) in zip(pts,pts.dropFirst()) where length(b-a)>0.00001 {
            let axis = normalize(b-a)
            let up = abs(axis.y)>0.95 ? SIMD3<Float>(1,0,0) : SIMD3<Float>(0,1,0)
            let x = normalize(cross(axis,up))*0.007
            let y = cross(axis,x)
            let offset = Int32(vertices.count)
            for i in 0..<6 {
                let angle = Float(i)*Float.pi/3
                let d = x*cos(angle)+y*sin(angle)
                vertices.append(SCNVector3(a+d))
                vertices.append(SCNVector3(b+d))
                let j = offset+Int32(i*2)
                let k = offset+Int32((i+1)%6*2)
                indices += [j,j+1,k,k,j+1,k+1]
            }
        }
        if !indices.isEmpty {
            let faces = SCNGeometryElement(indices:indices,primitiveType:.triangles)
            _ = add(SCNGeometry(sources:[SCNGeometrySource(vertices:vertices)],elements:[faces]),.systemMint)
        }
        if let start = pts.first { add(SCNSphere(radius:0.021),.systemOrange).simdPosition = start }
        add(SCNSphere(radius:0.025),.white).simdPosition = pts.last ?? .zero
        add(SCNSphere(radius:0.052),UIColor.systemMint.withAlphaComponent(0.25)).simdPosition = pts.last ?? .zero
    }
}
