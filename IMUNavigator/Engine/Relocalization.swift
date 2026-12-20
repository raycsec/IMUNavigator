import ARKit
import Combine
import Foundation
import simd

nonisolated struct Checkpoint: Codable {
    let map: Data
    let name: String
    let epoch: UUID
    let origin: Vector
    let distance: Double
    let path: [Vector]

    static let url = URL.applicationSupportDirectory.appendingPathComponent("LocalCheckpoint.plist")
}

final class Relocalization: ObservableObject {
    @Published var message = "环视周围环境，建立定位点"
    @Published var available = FileManager.default.fileExists(atPath:Checkpoint.url.path)
    @Published var searching = false
    @Published var progress = 0.0
    @Published var returning = false
    @Published var target: Vector?
    @Published var busy = false
    private let queue = DispatchQueue(label:"com.raysec.map",qos:.utility)
    private var saved: Checkpoint?
    private var request = UUID()
    private var deadline = 0.0
    private var route = [Vector]()
    private var gate = LockGate()
    private var sectors = Set<Int>()

    func cancel() {
        request = UUID()
        searching = false
        busy = false
        sectors.removeAll()
        progress = 0
        gate = LockGate()
    }

    func erase() {
        cancel()
        saved = nil
        available = false
        message = "定位点已清除"
        queue.async { try? FileManager.default.removeItem(at:Checkpoint.url) }
    }

    func scan(_ frame: ARFrame) {
        guard !searching, !busy, case .normal = frame.camera.trackingState else { return }
        let f = frame.camera.transform.columns.2
        if hypot(f.x,f.z)>0.45 {
            sectors.insert(Int(floor((atan2(Double(f.x),Double(f.z)) + .pi)*6 / .pi)) % 12)
        }
        let mapped = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
        let score = min(mapped ? 1 : 0.85, Double(sectors.count)/10)
        if progress != score { progress = score }
    }

    func save(_ session: ARSession, epoch: UUID, position: Vector, distance: Double, path: [Vector]) {
        guard !busy, !searching, progress >= 1, let frame = session.currentFrame,
              case .normal = frame.camera.trackingState else { message = "缓慢环扫并等待建图完成"; return }
        busy = true
        let id = request
        let name = UUID().uuidString
        let anchor = ARAnchor(name:name,transform:frame.camera.transform)
        message = "保存中"
        session.getCurrentWorldMap { [weak self] map,_ in
            guard let self else { return }
            guard let map else {
                DispatchQueue.main.async { self.busy = false; self.message = "建图失败，请重试" }
                return
            }
            map.anchors = [anchor]
            self.queue.async {
                do {
                    let data = try NSKeyedArchiver.archivedData(withRootObject:map,requiringSecureCoding:true)
                    let record = Checkpoint(map:data,name:name,epoch:epoch,origin:position,distance:distance,path:path)
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    let bytes = try encoder.encode(record)
                    try FileManager.default.createDirectory(at:Checkpoint.url.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try bytes.write(to:Checkpoint.url,options:[.atomic,.completeFileProtection])
                    DispatchQueue.main.async {
                        guard id == self.request else { return }
                        self.saved = record
                        self.available = true
                        self.busy = false
                        self.message = "已保存定位点"
                    }
                } catch {
                    DispatchQueue.main.async { self.busy = false; self.message = "无法保存地图" }
                }
            }
        }
    }

    func belongs(to epoch: UUID) -> Bool { saved?.epoch == epoch }

    func restore(_ session: ARSession) {
        guard available, !busy else { return }
        cancel()
        searching = true
        busy = true
        deadline = .infinity
        message = "对准原场景，缓慢环扫"
        let id = request
        queue.async {
            do {
                let record = try PropertyListDecoder().decode(Checkpoint.self,from:Data(contentsOf:Checkpoint.url))
                guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass:ARWorldMap.self,from:record.map) else { throw CocoaError(.fileReadCorruptFile) }
                DispatchQueue.main.async {
                    guard self.request == id else { return }
                    self.saved = record
                    self.deadline = ProcessInfo.processInfo.systemUptime+18
                    let config = ARWorldTrackingConfiguration()
                    config.worldAlignment = .gravityAndHeading
                    config.initialWorldMap = map
                    self.busy = false
                    session.run(config,options:[.resetTracking,.removeExistingAnchors])
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.request == id else { return }
                    self.busy = false
                    self.searching = false
                    self.message = "地图不可用，保持惯导"
                }
            }
        }
    }

    func expired(_ time: Double) -> Bool { searching && time > deadline }

    func match(_ frame: ARFrame, position: Vector) -> (Checkpoint,Vector)? {
        guard !busy, let saved, case .normal = frame.camera.trackingState,
              let anchor = frame.anchors.first(where:{ $0.name == saved.name }) else { gate = LockGate(); return nil }
        let p = anchor.transform.columns.3
        let delta = position-Vector(Double(p.x),-Double(p.z),Double(p.y))
        guard gate.accept(delta,time:frame.timestamp) else { return nil }
        searching = false
        message = "已恢复原定位点坐标"
        return (saved,saved.origin+delta)
    }

    func backtrack(_ points: [Vector]) {
        if returning || points.isEmpty {
            returning = false
            target = nil
            route = []
            return
        }
        route = points
        target = route.last
        returning = true
    }

    func advance(_ position: Vector) {
        guard returning else { return }
        while let last = route.last, length(position-last)<0.85 { route.removeLast() }
        if target != route.last { target = route.last }
        if route.isEmpty { returning = false; message = "已回到起点" }
    }
}
