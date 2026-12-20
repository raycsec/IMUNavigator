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
        result.x += rebase.shift.x
        result.y += rebase.shift.y
        result.z += rebase.shift.z
        return result
    }
}

nonisolated struct TrackingPoint: Codable, Identifiable {
    let id: Int
    let timestamp: TimeInterval
    let source: TrackingSource
    
    var x: Double; var y: Double; var z: Double
    let speed: Double; let heading: Double
    let stepDisplacement: Double; let headingChange: Double
    let distanceFromStart: Double; let bearingFromStart: Double
    
    let cumulativeError: Double
    let instantaneousError: Double?
    let residual: Double
    let accResidual: Double?
    let isZUPTActive: Bool
    let slamConfidence: String
    
    var recoveredDistance: Double?
    var gapSeconds: Double?
    var resX: Double?
    var resY: Double?
    
    let latitude: Double?
    let longitude: Double?
    let gnssAccuracy: Double?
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
}
