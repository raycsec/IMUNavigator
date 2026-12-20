import ARKit
import UIKit
import simd

enum SceneDepth {
    static func configuration() -> ARWorldTrackingConfiguration {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravityAndHeading
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        return config
    }

    static func inspect(_ frame: ARFrame, body: ((_ u: Double,_ v: Double) -> Float?) -> Void) {
        guard let sample = frame.sceneDepth, let confidence = sample.confidenceMap else {
            body { _,_ in nil }
            return
        }
        let depth = sample.depthMap
        let w = CVPixelBufferGetWidth(depth)
        let h = CVPixelBufferGetHeight(depth)
        guard CVPixelBufferGetWidth(confidence) == w, CVPixelBufferGetHeight(confidence) == h,
              CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else {
            body { _,_ in nil }
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly) == kCVReturnSuccess else {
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
        body { u,v in
            guard u>=0,v>=0,u<1,v<1 else { return nil }
            let x = Int(u*Double(w))
            let y = Int(v*Double(h))
            guard c.load(fromByteOffset:y*cStride+x,as:UInt8.self) == UInt8(ARConfidenceLevel.high.rawValue) else { return nil }
            let d = z.load(fromByteOffset:y*zStride+x*4,as:Float.self)
            return d>0.2 && d<6 ? d : nil
        }
    }

    static func coverage(_ frame: ARFrame) -> Double? {
        guard frame.sceneDepth != nil else { return nil }
        var count = 0
        inspect(frame) { sample in
            for y in 0..<6 {
                for x in 0..<8 where sample((Double(x)+0.5)/8,(Double(y)+0.5)/6) != nil { count += 1 }
            }
        }
        return Double(count)/48
    }
}

final class WorldTrail {
    let line = CAShapeLayer()
    let target = UIImageView(image:UIImage(systemName:"scope"))
    var points = [Vector]()
    var destination: Vector?
    var worldYaw = 0.0
    var origin: Vector?
    var lastTime = -Double.infinity

    func attach(to view: UIView) {
        line.fillColor = nil
        line.lineWidth = 4
        line.strokeColor = UIColor.systemMint.cgColor
        line.lineCap = .round
        line.lineJoin = .round
        line.shadowColor = UIColor.black.cgColor
        line.shadowOpacity = 0.8
        line.shadowRadius = 2
        target.tintColor = .systemOrange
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

    func render(_ frame: ARFrame, view: UIView, orientation: UIInterfaceOrientation) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        line.path = nil
        target.isHidden = true
        guard let origin, case .normal = frame.camera.trackingState,
              frame.timestamp-lastTime < 0.26, frame.timestamp >= lastTime-0.04 else { return }
        let size = view.bounds.size
        guard size.width>0,size.height>0 else { return }
        let transform = frame.displayTransform(for:orientation,viewportSize:size)
        let camera = frame.camera
        let inverse = camera.transform.inverse
        let k = camera.intrinsics
        let resolution = camera.imageResolution
        let path = CGMutablePath()
        SceneDepth.inspect(frame) { sample in
            func project(_ point: Vector) -> CGPoint? {
                let p = FrameContinuity.rotate(point-origin,by:-worldYaw)
                let local = inverse * SIMD4<Float>(Float(p.x),Float(p.z),Float(-p.y),1)
                let depth = -local.z
                guard depth>0.15,depth<45 else { return nil }
                let u = Double(k[0].x*local.x/depth+k[2].x)/resolution.width
                let v = Double(k[2].y-k[1].y*local.y/depth)/resolution.height
                guard u>=0,u<1,v>=0,v<1 else { return nil }
                if let hit = sample(u,v), depth > hit+0.18 { return nil }
                let q = CGPoint(x:u,y:v).applying(transform)
                return CGPoint(x:q.x*size.width,y:q.y*size.height)
            }
            var previous: Vector?
            var visible = false
            for point in points {
                defer { previous = point }
                guard let q = project(point) else { visible = false; continue }
                if visible, let previous, length(point-previous)<2.5 {
                    path.addLine(to:q)
                } else { path.move(to:q) }
                visible = true
            }
            if let destination, let p = project(destination) {
                target.center = p
                target.isHidden = false
            }
        }
        line.path = path
    }
}
