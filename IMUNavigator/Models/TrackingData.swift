import Foundation
import simd

nonisolated enum TrackingSource: String, Codable {
    case arkitVIO = "VIO"
    case pedometerPDR = "PDR"
    case neuralNR = "NR"
    case imuFallback = "Pure_IMU"
}

nonisolated struct SessionMetadata: Codable {
    let startTime: Date
    let recordingMode: String
    let timeInterval: Double
    let spaceInterval: Double
    let initialLatitude: Double?
    let initialLongitude: Double?
    let initialBarometerAlt: Double?
}

nonisolated struct TrackingSession: Codable, Identifiable {
    let id: UUID
    let metadata: SessionMetadata
    var endTime: Date?
    var points: [TrackingPoint]
    var totalDistance: Double
    var geoReference: GeoReference?
    var prefixPath: [SIMD3<Double>]?
    var rebase: RouteRebase?

    func preview(_ point: TrackingPoint) -> TrackingPoint {
        guard let rebase,point.id<=rebase.lastID else { return point }
        var result = point
        let p = rebase.apply(SIMD3(point.x,point.y,point.z))
        result.x = p.x
        result.y = p.y
        result.z = p.z
        result.heading = (point.heading-(rebase.yaw ?? 0)*180 / .pi+360).truncatingRemainder(dividingBy:360)
        result.distanceFromStart = length(p)
        result.bearingFromStart = (atan2(p.x,p.y)*180 / .pi+360).truncatingRemainder(dividingBy:360)
        return result
    }
}

nonisolated struct TrackingPoint: Codable, Identifiable {
    let id: Int
    let timestamp: TimeInterval
    let source: TrackingSource
    
    var x: Double; var y: Double; var z: Double
    let speed: Double; var heading: Double
    // Keep the numeric field for older readers. New readers distinguish unavailable,
    // confirmed zero, and legacy archives whose ground-speed provenance is unknown.
    // Nil preserves the historic handset-bearing convention. A fresh scalar
    // ground speed alone does not supply a vehicle travel direction.
    var vehicleCourseAvailable: Bool? = nil
    // Absent in older archives. Camera-free 428 does not present arbitrary
    // inertial yaw as a global heading in the absence of a directional reference.
    var referenceHeadingAvailable: Bool? = nil
    var displayedHeading:Double? { referenceHeadingAvailable != false && vehicleCourseAvailable != false && heading.isFinite ? heading : nil }
    var groundSpeedAvailable: Bool? = nil
    var groundSpeedSource: String? = nil
    var recordedSpeed: Double? {
        guard groundSpeedAvailable != false, speed.isFinite, speed >= 0 else { return nil }
        return speed
    }
    let stepDisplacement: Double; let headingChange: Double
    var distanceFromStart: Double; var bearingFromStart: Double
    
    let cumulativeError: Double
    let instantaneousError: Double?
    let residual: Double
    let accResidual: Double?
    let isZUPTActive: Bool
    let slamConfidence: String
    
    var recoveredDistance: Double?
    var gapSeconds: Double?
    // Coordinate seam, not a fabricated duration of missing sensor input.
    var coordinateBreak:Bool? = nil
    var startsNewSegment:Bool { coordinateBreak==true || (gapSeconds ?? 0)>0 || (recoveredDistance ?? 0)>0 }
    var resX: Double?
    var resY: Double?
    
    let latitude: Double?
    let longitude: Double?
    let gnssAccuracy: Double?
    // nil stamp = pre-427 archive. A present stamp without a projection explicitly
    // means no geographic estimate was available/allowed at acquisition time.
    var mapStamp: TrackingMapStamp? = nil
    let gnssAltitude: Double?
    let barometerAltitude: Double?
    let acceleration: SIMD3<Double>?
    let rotationRate: SIMD3<Double>?
    let bleDevices: [BLEDevice]?
}

nonisolated struct BLEDevice: Codable { let identifier: String; let rssi: Int }

nonisolated struct RouteRebase: Codable {
    let lastID: Int
    let shift: SIMD3<Double>
    var yaw: Double?

    func apply(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let angle = yaw ?? 0
        let c = cos(angle), s = sin(angle)
        return shift + SIMD3(c*point.x-s*point.y, s*point.x+c*point.y, point.z)
    }
}

nonisolated struct TrackingMapStamp: Codable, Sendable {
    var fixTime: Double?
    var systemUsable: Bool?
    var fused: SIMD2<Double>?
    var fitAccuracy: Double?
    var aligned = false
    var weak = false
    var clockEpoch: UInt64?
}
