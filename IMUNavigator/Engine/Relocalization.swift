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
    var geoReference: GeoReference?
    var frameYaw: Double?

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
    private var runTime = Double.infinity
    private var route = RouteRecovery()
    private var gate = RouteLock()
    private var sectors = Set<Int>()

    func cancel() {
        if busy || searching { message = available ? "定位点已保留" : "环视周围环境，建立定位点" }
        request = UUID()
        runTime = .infinity
        searching = false
        busy = false
        sectors.removeAll()
        progress = 0
        gate = RouteLock()
    }

    func erase() {
        cancel()
        saved = nil
        available = false
        message = "定位点已清除"
        let id = request
        queue.async {
            let fm = FileManager.default
            try? fm.removeItem(at:Checkpoint.url)
            if fm.fileExists(atPath:Checkpoint.url.path) {
                DispatchQueue.main.async {
                    guard self.request == id else { return }
                    self.available = true
                    self.message = "无法删除定位点"
                }
            }
        }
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

    func save(_ session: ARSession, epoch: UUID, position: Vector, distance: Double, path: [Vector], reference: GeoReference?, frameYaw: Double, completion: @escaping () -> Void) {
        guard !busy, !searching, progress >= 1, let frame = session.currentFrame,
              case .normal = frame.camera.trackingState else { message = "缓慢环扫并等待建图完成"; return }
        busy = true
        request = UUID()
        let id = request
        let name = UUID().uuidString
        let anchor = ARAnchor(name:name,transform:frame.camera.transform)
        message = "保存中"
        session.getCurrentWorldMap { [weak self] map,_ in
            guard let self else { return }
            guard let map else {
                DispatchQueue.main.async {
                    guard id == self.request else { return }
                    self.busy = false
                    self.message = "建图失败，请重试"
                }
                return
            }
            map.anchors = [anchor]
            self.queue.async {
                do {
                    let data = try NSKeyedArchiver.archivedData(withRootObject:map,requiringSecureCoding:true)
                    let record = Checkpoint(map:data,name:name,epoch:epoch,origin:position,distance:distance,path:path,geoReference:reference,frameYaw:frameYaw)
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    let bytes = try encoder.encode(record)
                    let folder = Checkpoint.url.deletingLastPathComponent()
                    let staged = folder.appendingPathComponent(".checkpoint-" + id.uuidString)
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    try bytes.write(to:staged,options:[.atomic,.completeFileProtection])
                    DispatchQueue.main.async {
                        let fm = FileManager.default
                        defer { try? fm.removeItem(at:staged) }
                        guard id == self.request else { return }
                        self.busy = false
                        do {
                            if fm.fileExists(atPath:Checkpoint.url.path) {
                                _ = try fm.replaceItemAt(Checkpoint.url,withItemAt:staged,options:.usingNewMetadataOnly)
                            } else {
                                try fm.moveItem(at:staged,to:Checkpoint.url)
                            }
                            self.saved = record
                            self.available = true
                            self.message = "已保存定位点"
                            completion()
                        } catch { self.message = "无法替换定位点" }
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard id == self.request else { return }
                        self.busy = false
                        self.message = "无法保存地图"
                    }
                }
            }
        }
    }

    func belongs(to epoch: UUID) -> Bool { saved?.epoch == epoch }

    @discardableResult
    func restore(_ session: ARSession, completion: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard available, !busy else { return false }
        cancel()
        searching = true
        busy = true
        deadline = ProcessInfo.processInfo.systemUptime+18
        message = "对准原场景，缓慢环扫"
        let id = request
        queue.async {
            do {
                let record = try PropertyListDecoder().decode(Checkpoint.self,from:Data(contentsOf:Checkpoint.url))
                guard record.distance.isFinite, (record.frameYaw ?? 0).isFinite, record.distance >= 0, length(record.origin).isFinite,
                      record.path.count <= 3072, record.path.allSatisfy({ length($0).isFinite }),
                      let map = try NSKeyedUnarchiver.unarchivedObject(ofClass:ARWorldMap.self,from:record.map),
                      map.anchors.contains(where:{ $0.name == record.name })
                else { throw CocoaError(.fileReadCorruptFile) }
                DispatchQueue.main.async {
                    guard self.request == id else { return }
                    self.saved = record
                    let config = SceneDepth.configuration()
                    config.initialWorldMap = map
                    self.busy = false
                    self.runTime = ProcessInfo.processInfo.systemUptime
                    self.deadline = self.runTime+18
                    session.run(config,options:[.resetTracking,.removeExistingAnchors])
                    completion(true)
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.request == id else { return }
                    self.busy = false
                    self.searching = false
                    self.message = "地图不可用，保留当前轨迹"
                    completion(false)
                }
            }
        }
        return true
    }

    func expired(_ time: Double) -> Bool { searching && time > deadline }

    func match(_ frame: ARFrame, position: Vector) -> (Checkpoint,Vector)? {
        guard searching, !busy, frame.timestamp >= runTime, frame.timestamp <= deadline,
              let saved, case .normal = frame.camera.trackingState,
              let anchor = frame.anchors.first(where:{ $0.name == saved.name }) else { gate = RouteLock(); return nil }
        let p = anchor.transform.columns.3
        guard let aligned = gate.resolve(expected:saved.name,observed:anchor.name,time:frame.timestamp,
                                         launched:runTime,normal:true,origin:saved.origin,camera:position,
                                         anchor:Vector(Double(p.x),-Double(p.z),Double(p.y))) else { return nil }
        searching = false
        message = "已恢复原定位点坐标"
        return (saved,saved.origin + FrameContinuity.rotate(aligned-saved.origin,by:saved.frameYaw ?? 0))
    }

    func backtrack(_ points: [Vector]) {
        route.begin(returning ? [] : points)
        target = route.target
        returning = target != nil
    }

    func advance(_ position: Vector) {
        guard returning else { return }
        route.advance(to:position)
        if target != route.target { target = route.target }
        if route.target == nil { returning = false; message = "已回到起点" }
    }
}
