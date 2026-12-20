import ARKit
import UIKit
import simd

enum SceneDepth {
    static func configuration(legacyHeading: Bool = false) -> ARWorldTrackingConfiguration {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = legacyHeading ? .gravityAndHeading : .gravity
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        return config
    }

    private static let meter = DepthCoverage()
    static func coverage(_ frame: ARFrame) -> Double? { meter.sample(frame) }
}

private final class DepthCoverage {
    private let worker = DispatchQueue(label:"com.raysec.depth.coverage",qos:.utility)
    private var working = false
    private var recent: (Double,Double)?
    private var invalidBefore = -Double.infinity

    func sample(_ frame: ARFrame) -> Double? {
        let time = frame.timestamp
        guard let buffers = DepthBuffers(frame) else {
            invalidBefore = time
            recent = nil
            return nil
        }
        if !working {
            working = true
            worker.async { [weak self] in
                let value = buffers.coverage()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.working = false
                    if time>self.invalidBefore { self.recent = (time,value) }
                }
            }
        }
        guard let (stamp,value) = recent, time>=stamp, time-stamp<0.65 else { return nil }
        return value
    }
}

nonisolated struct DepthBuffers: @unchecked Sendable {
    private let depth: CVPixelBuffer
    private let confidence: CVPixelBuffer

    @MainActor init?(_ frame: ARFrame) {
        guard let data = frame.sceneDepth, let quality = data.confidenceMap else { return nil }
        depth = data.depthMap
        confidence = quality
    }

    func coverage() -> Double {
        var count = 0
        inspect { sample in
            for y in 0..<6 {
                for x in 0..<8 where sample((Double(x)+0.5)/8,(Double(y)+0.5)/6) != nil { count += 1 }
            }
        }
        return Double(count)/48
    }

    func inspect(_ body: ((_ u: Double,_ v: Double) -> Float?) -> Void) {
        let w = CVPixelBufferGetWidth(depth)
        let h = CVPixelBufferGetHeight(depth)
        guard w>0,h>0,CVPixelBufferGetWidth(confidence)==w,CVPixelBufferGetHeight(confidence)==h,
              CVPixelBufferGetPixelFormatType(depth)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence)==kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(depth,.readOnly)==kCVReturnSuccess else {
            body { _,_ in nil }
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly)==kCVReturnSuccess else {
            body { _,_ in nil }
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let z = CVPixelBufferGetBaseAddress(depth), let c = CVPixelBufferGetBaseAddress(confidence) else {
            body { _,_ in nil }
            return
        }
        let zStride = CVPixelBufferGetBytesPerRow(depth)
        let cStride = CVPixelBufferGetBytesPerRow(confidence)
        let high = UInt8(ARConfidenceLevel.high.rawValue)
        body { u,v in
            guard u>=0,v>=0,u<1,v<1 else { return nil }
            let x = Int(u*Double(w))
            let y = Int(v*Double(h))
            guard c.load(fromByteOffset:y*cStride+x,as:UInt8.self)==high else { return nil }
            let d = z.load(fromByteOffset:y*zStride+x*4,as:Float.self)
            return d>0.2 && d<6 ? d : nil
        }
    }
}

nonisolated struct ProjectedTrail: @unchecked Sendable {
    let path: CGPath?
    let destination: CGPoint?
}

nonisolated struct TrailProjection: @unchecked Sendable {
    let points: [Vector]
    let destination: Vector?
    let origin: Vector
    let yaw: Double
    let pose: simd_float4x4
    let lens: simd_float3x3
    let resolution: CGSize
    let transform: CGAffineTransform
    let size: CGSize
    let depth: DepthBuffers?

    func render() -> ProjectedTrail {
        let inverse = pose.inverse
        let c = Float(cos(yaw)), s = Float(sin(yaw))
        let fx = Double(lens[0].x)/resolution.width, fy = Double(lens[1].y)/resolution.height
        let cx = Double(lens[2].x)/resolution.width, cy = Double(lens[2].y)/resolution.height
        let path = CGMutablePath()
        var target: CGPoint?
        func build(_ sample: (Double,Double) -> Float?) {
            func project(_ point: Vector) -> CGPoint? {
                let p = point-origin
                guard length_squared(p)<8100 else { return nil }
                let x = Float(p.x), y = Float(p.y)
                let local = inverse * SIMD4<Float>(c*x+s*y,Float(p.z),s*x-c*y,1)
                let depth = -local.z
                guard depth>0.15,depth<45 else { return nil }
                let u = Double(local.x/depth)*fx+cx
                let v = cy-Double(local.y/depth)*fy
                guard u>=0,u<1,v>=0,v<1 else { return nil }
                if let hit = sample(u,v), depth>hit+0.18 { return nil }
                let q = CGPoint(x:u,y:v).applying(transform)
                return CGPoint(x:q.x*size.width,y:q.y*size.height)
            }
            var previous: Vector?
            var last: CGPoint?
            for p in points {
                guard let q = project(p) else { previous = nil; last = nil; continue }
                if let previous, let last, length_squared(previous-p)<6.25 {
                    let dx = last.x-q.x, dy = last.y-q.y
                    if dx*dx+dy*dy<0.36 { continue }
                    path.addLine(to:q)
                } else { path.move(to:q) }
                previous = p
                last = q
            }
            if let destination { target = project(destination) }
        }
        if let depth { depth.inspect(build) } else { build { _,_ in nil } }
        return ProjectedTrail(path:path.isEmpty ? nil : path.copy(),destination:target)
    }
}

final class WorldTrail {
    private let line = CAShapeLayer()
    private let target = UIImageView(image:UIImage(systemName:"scope"))
    var points = [Vector]()
    var destination: Vector?
    var worldYaw = 0.0
    var origin: Vector?
    var lastTime = -Double.infinity

    func attach(to view: UIView) {
        line.fillColor = nil
        line.lineWidth = 4
        line.strokeColor = UIColor(red:0.725,green:0.851,blue:0.91,alpha:1).cgColor
        line.lineCap = .round
        line.lineJoin = .round
        line.shadowColor = UIColor.black.cgColor
        line.shadowOpacity = 0.8
        line.shadowRadius = 2
        target.tintColor = UIColor(red:0.94,green:0.781,blue:0.611,alpha:1)
        target.bounds.size = CGSize(width:30,height:30)
        target.contentMode = .scaleAspectFit
        target.layer.shadowColor = UIColor.black.cgColor
        target.layer.shadowOpacity = 0.85
        target.layer.shadowRadius = 2
        target.isHidden = true
        target.isUserInteractionEnabled = false
        view.layer.addSublayer(line)
        view.addSubview(target)
    }

    func snapshot(_ frame: ARFrame, size: CGSize, orientation: UIInterfaceOrientation) -> TrailProjection? {
        guard let origin, !points.isEmpty || destination != nil,
              case .normal = frame.camera.trackingState,
              frame.timestamp-lastTime<0.26, frame.timestamp>=lastTime-0.04 else { return nil }
        return TrailProjection(points:points,destination:destination,origin:origin,yaw:worldYaw,
                               pose:frame.camera.transform,lens:frame.camera.intrinsics,
                               resolution:frame.camera.imageResolution,
                               transform:frame.displayTransform(for:orientation,viewportSize:size),
                               size:size,depth:DepthBuffers(frame))
    }

    func display(_ result: ProjectedTrail?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        line.path = result?.path
        target.isHidden = result?.destination == nil
        if let location = result?.destination { target.center = location }
    }
}
