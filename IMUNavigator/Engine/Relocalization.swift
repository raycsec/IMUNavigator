import ARKit
import Combine
import Foundation
import os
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
    var gravityOnly: Bool?
    var routeSampleID: Int?

    static let url = URL.applicationSupportDirectory.appendingPathComponent("LocalCheckpoint.plist")
    static let endpointURL = URL.applicationSupportDirectory.appendingPathComponent("ReturnEndpoint.plist")

    func valid(endpoint: Bool) -> Bool {
        guard distance.isFinite, distance>=0, (frameYaw ?? 0).isFinite, length(origin).isFinite,
              path.count<=3072, path.allSatisfy({ length($0).isFinite }) else { return false }
        return !endpoint || (path.count>=2 && path.last == origin)
    }
}

private nonisolated enum EndpointFiles {
    private struct State: Sendable {
        var pending = [UUID:UUID]()
        var newest: UUID?
    }
    private static let state = OSAllocatedUnfairLock(initialState:State())
    private static let cleanup = DispatchQueue(label:"com.raysec.map.cleanup",qos:.utility)
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("ReturnEndpoints",isDirectory:true)
    static let limit = 128 * 1024 * 1024

    static func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString+".plist") }

    static func reserve(_ id: UUID, token: UUID) {
        state.withLock { $0.pending[id] = token }
    }

    static func cancel(_ token: UUID) {
        state.withLock { state in
            if let id = state.pending.first(where:{ $0.value == token })?.key { state.pending[id] = nil }
        }
    }

    static func remove(_ id: UUID) {
        state.withLock { state in
            state.pending[id] = nil
            try? FileManager.default.removeItem(at:url(id))
        }
    }

    static func publish(_ staged: URL, to destination: URL, archive: UUID?, token: UUID) throws {
        try state.withLock { state in
            let fm = FileManager.default
            if let archive, state.pending[archive] != token { throw CocoaError(.userCancelled) }
            if fm.fileExists(atPath:destination.path) {
                _ = try fm.replaceItemAt(destination,withItemAt:staged,options:.usingNewMetadataOnly)
            } else {
                try fm.moveItem(at:staged,to:destination)
            }
            if let archive {
                state.pending[archive] = nil
                state.newest = token
            }
        }
        if let archive { cleanup.async { prune(keeping:archive,token:token) } }
    }

    private static func prune(keeping newest: UUID, token: UUID) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys)) else { return }
        var entries = [(id:UUID,size:Int,date:Date)]()
        for file in urls {
            guard let info = try? file.resourceValues(forKeys:keys), info.isRegularFile == true else { continue }
            if file.lastPathComponent.hasPrefix(".checkpoint-"),
               let modified = info.contentModificationDate, modified.timeIntervalSinceNow < -3600 {
                try? fm.removeItem(at:file)
                continue
            }
            guard file.pathExtension == "plist", let size = info.fileSize,
                  let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent) else { continue }
            entries.append((id,size,id == newest ? .distantFuture : info.contentModificationDate ?? .distantPast))
        }
        var bytes = 0
        for (i,entry) in entries.sorted(by:{ $0.date>$1.date }).enumerated() {
            bytes += entry.size
            if entry.id != newest && (i>=16 || bytes>limit) {
                state.withLock { state in
                    if state.newest == token { try? FileManager.default.removeItem(at:url(entry.id)) }
                }
            }
        }
    }
}

final class Relocalization: ObservableObject {
    private nonisolated static var waypointDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("JourneyWaypoints",isDirectory:true)
    }
    nonisolated static func waypointSlots(_ id:UUID) -> [Int] { JourneyBookmarks.available(id,in:waypointDirectory) }
    nonisolated static func hasWaypoint(_ id: UUID, slot:Int? = nil) -> Bool { slot.map { JourneyBookmarks.contains(id,in:waypointDirectory,slot:$0) } ?? !waypointSlots(id).isEmpty }
    nonisolated static func removeWaypoint(_ id: UUID, slot:Int? = nil) throws {
        for i in slot.map({ [$0] }) ?? Array(JourneyBookmarks.slots) { try JourneyBookmarks.remove(id,in:waypointDirectory,slot:i) }
    }

    nonisolated static func hasEndpoint(_ id: UUID) -> Bool {
        let info = try? EndpointFiles.url(id).resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        return info?.isRegularFile == true && (1...EndpointFiles.limit).contains(info?.fileSize ?? 0)
    }

    nonisolated static func removeEndpoint(_ id: UUID) { EndpointFiles.remove(id) }

    @Published var message = "环视周围环境，建立定位点"
    @Published private(set) var available = FileManager.default.fileExists(atPath:Checkpoint.url.path)
    @Published private(set) var endpointAvailable = FileManager.default.fileExists(atPath:Checkpoint.endpointURL.path)
    @Published private(set) var endpoint = false
    private(set) var historyID: UUID?
    private(set) var usingWaypoint = false
    private(set) var waypointSlot = 0
    private(set) var pointGoal = false
    var desiredGoal:PersonalRouteGoal?
    private(set) var selectedReturnPath:[Vector]?
    var selectedAvailable: Bool {
        if let historyID { return usingWaypoint ? Self.hasWaypoint(historyID,slot:waypointSlot) : Self.hasEndpoint(historyID) }
        return endpoint ? endpointAvailable : available
    }
    @Published var searching = false
    @Published var progress = 0.0
    @Published var returning = false
    @Published var target: Vector?
    @Published var busy = false
    private let queue = DispatchQueue(label:"com.raysec.map",qos:.utility)
    private var saved: Checkpoint?
    private var request = UUID()
    private var deletions = [Bool:UUID]()
    private var deadline = 0.0
    private var runTime = Double.infinity
    private var route = RouteRecovery()
    private var gate = RouteLock()
    private var scanWindow = ScanWindow()
    private var scanExpiry: Task<Void,Never>?
    private var scanWake = Double.infinity
    private var automaticWaypoint = false
    // An optional background capture must not delay the explicit endpoint
    // capture on Stop, or discard the scan accumulated for that action.
    func yieldAutomaticWaypoint() {
        guard automaticWaypoint else { return }
        _ = takeFailure()
        request = UUID()
        busy = false
        message = "环视周围环境，建立定位点"
    }
    private var saveFailure: (() -> Void)?
    private var saveTimeout: Task<Void,Never>?

    func beginTrip(endpoint: Bool, historyID: UUID? = nil, waypoint: Bool = false, slot:Int = 0) {
        resetTrip()
        desiredGoal=nil
        selectedReturnPath=nil
        self.waypointSlot = slot
        self.historyID = historyID
        self.usingWaypoint = historyID != nil && waypoint
        self.endpoint = historyID != nil || endpoint
    }

    private func resetTrip() {
        cancel()
        saved = nil
        backtrack([])
        message = "环视周围环境，建立定位点"
    }

    func resetScan() {
        scanExpiry?.cancel()
        scanExpiry = nil
        scanWake = .infinity
        scanWindow.reset()
        if progress != 0 { progress = 0 }
    }

    func cancel() {
        let failure = takeFailure()
        if busy || searching {
            if selectedAvailable { message = endpoint ? "回溯路线已保留" : "定位点已保留" }
            else { message = "环视周围环境，建立定位点" }
        }
        EndpointFiles.cancel(request)
        request = UUID()
        runTime = .infinity
        deadline = 0
        searching = false
        busy = false
        resetScan()
        gate = RouteLock()
        if let failure { DispatchQueue.main.async { failure() } }
    }

    func erase() { erase(endpoint:false) }
    func eraseEndpoint() { erase(endpoint:true) }

    private func setAvailable(_ exists: Bool, endpoint: Bool) {
        if endpoint { endpointAvailable = exists }
        else { available = exists }
    }

    private func erase(endpoint slot: Bool) {
        if historyID == nil && endpoint == slot {
            resetTrip()
            message = slot ? "回溯路线已清除" : "定位点已清除"
        }
        setAvailable(false,endpoint:slot)
        let url = slot ? Checkpoint.endpointURL : Checkpoint.url
        let operation = request
        let id = UUID()
        deletions[slot] = id
        queue.async {
            let fm = FileManager.default
            try? fm.removeItem(at:url)
            let exists = fm.fileExists(atPath:url.path)
            DispatchQueue.main.async {
                guard self.deletions[slot] == id else { return }
                self.deletions[slot] = nil
                if exists {
                    self.setAvailable(true,endpoint:slot)
                    if self.request == operation && self.historyID == nil && self.endpoint == slot {
                        self.message = slot ? "无法删除回溯路线" : "无法删除定位点"
                    }
                }
            }
        }
    }

    func scan(_ frame: ARFrame, seconds: Double) {
        guard !searching,!busy else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let stable: Bool
        let relocalizing: Bool
        switch frame.camera.trackingState {
        case .normal: stable = true; relocalizing = false
        case .limited(.relocalizing): stable = false; relocalizing = true
        default: stable = false; relocalizing = false
        }
        let p = frame.camera.transform.columns.3
        let f = frame.camera.transform.columns.2
        let mapped = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
        scanWindow.observe(time:frame.timestamp,now:now,seconds:seconds,
                           position:SIMD3(p.x,p.y,p.z),direction:SIMD3(f.x,f.y,f.z),
                           stable:stable,mapped:mapped,relocalizing:relocalizing)
        publishScan(at:now)
        if progress>=1 && (message == "缓慢环扫并等待建图完成" || message == "请等待视觉追踪正常") {
            message = "环视周围环境，建立定位点"
        }
    }

    func updateScanWindow(seconds: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        scanWindow.advance(to:now,seconds:seconds)
        publishScan(at:now)
    }

    private func publishScan(at now: Double) {
        let score = scanWindow.progress
        if progress != score { progress = score }
        guard let next = scanWindow.nextExpiry else {
            scanExpiry?.cancel()
            scanExpiry = nil
            scanWake = .infinity
            return
        }
        guard next<scanWake else { return }
        scanExpiry?.cancel()
        scanWake = next
        scanExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(max(0.01,next-now))) }
            catch { return }
            guard let self,!Task.isCancelled else { return }
            self.scanWake = .infinity
            self.scanExpiry = nil
            self.updateScanWindow(seconds:self.scanWindow.seconds)
        }
    }

    private func validScan(_ frame: ARFrame?, automatic: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        defer { publishScan(at:now) }
        guard let frame,case .normal = frame.camera.trackingState else {
            scanWindow.advance(to:now)
            return false
        }
        let p = frame.camera.transform.columns.3
        let mapped = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
        let features = automatic ? (frame.rawFeaturePoints?.points.count ?? 0) : 0
        return scanWindow.canSave(time:frame.timestamp,now:now,position:SIMD3(p.x,p.y,p.z),
                                  stable:true,mapped:mapped,automatic:automatic,features:features)
    }

    private func takeFailure() -> (() -> Void)? {
        automaticWaypoint = false
        saveTimeout?.cancel()
        saveTimeout = nil
        let callback = saveFailure
        saveFailure = nil
        return callback
    }

    private func failSave(_ id: UUID, _ reason: String) {
        guard request==id,busy,!searching else { return }
        EndpointFiles.cancel(id)
        request = UUID()
        let failure = takeFailure()
        busy = false
        message = reason
        failure?()
    }

    func save(_ session: ARSession, epoch: UUID, position: Vector, distance: Double, path: [Vector],
              reference: GeoReference?, frameYaw: Double, saveEndpoint: Bool, automatic: Bool = false, waypointOnly: Bool = false, archiveSlot:Int? = 0, routeSampleID:Int? = nil,
              failure: (() -> Void)? = nil, completion: @escaping () -> Void) {
        guard !busy,!searching else { failure?(); return }
        let current = session.currentFrame
        guard validScan(current,automatic:automatic),let frame = current else {
            if !automatic { message = "缓慢环扫并等待建图完成" }
            failure?()
            return
        }
        automaticWaypoint = waypointOnly
        let slot = saveEndpoint
        let url = slot ? EndpointFiles.url(epoch) : Checkpoint.url
        let path = path.count<=3072 && path.last == position ? path : RouteRecovery.bounded(path,end:position)
        busy = true
        request = UUID()
        let id = request
        saveFailure = failure
        saveTimeout = Task { @MainActor [self] in
            do { try await Task.sleep(for:.seconds(automatic ? 3 : 8)) }
            catch { return }
            self.failSave(id,"无法保存地图")
        }
        if slot { EndpointFiles.reserve(epoch,token:id) }
        let name = UUID().uuidString
        let anchor = ARAnchor(name:name,transform:frame.camera.transform)
        let gravityOnly = session.configuration?.worldAlignment == .gravity
        message = "保存中"
        session.getCurrentWorldMap { [weak self] map,_ in
            guard let self else { EndpointFiles.cancel(id); return }
            guard let map else {
                DispatchQueue.main.async { self.failSave(id,"建图失败，请重试") }
                return
            }
            map.anchors = [anchor]
            self.queue.async {
                do {
                    let data = try NSKeyedArchiver.archivedData(withRootObject:map,requiringSecureCoding:true)
                    let record = Checkpoint(map:data,name:name,epoch:epoch,origin:position,distance:distance,path:path,geoReference:reference,frameYaw:frameYaw,gravityOnly:gravityOnly,routeSampleID:routeSampleID)
                    guard record.valid(endpoint:slot || waypointOnly) else { throw CocoaError(.fileWriteUnknown) }
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    let bytes = try encoder.encode(record)
                    if waypointOnly && bytes.count>JourneyBookmarks.byteLimit { throw CocoaError(.fileWriteOutOfSpace) }
                    if slot && bytes.count>EndpointFiles.limit { throw CocoaError(.fileWriteOutOfSpace) }
                    let folder = url.deletingLastPathComponent()
                    let staged = folder.appendingPathComponent(".checkpoint-" + id.uuidString)
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    try bytes.write(to:staged,options:[.atomic,.completeFileProtection])
                    DispatchQueue.main.async {
                        let fm = FileManager.default
                        defer { EndpointFiles.cancel(id); try? fm.removeItem(at:staged) }
                        guard id == self.request, self.busy else { return }
                        do {
                            if waypointOnly {
                                guard let archiveSlot,UserDefaults.standard.bool(forKey:"retainJourneyWaypoints") else {
                                    self.yieldAutomaticWaypoint(); return
                                }
                                // Publish this one map, without displacing the user's last manual checkpoint.
                                try JourneyBookmarks.retain(staged,id:epoch,in:Self.waypointDirectory,slot:archiveSlot)
                                _ = self.takeFailure()
                                self.busy = false
                                self.message = "已保存沿途定位点"
                                completion()
                                return
                            }
                            try EndpointFiles.publish(staged,to:url,archive:slot ? epoch : nil,token:id)
                            _ = self.takeFailure()
                            self.busy = false
                            if !slot {
                                if !self.endpoint { self.saved = record }
                                self.deletions[false] = nil
                                self.available = true
                            }
                            self.message = slot ? "已保存回溯路线" : "已保存定位点"
                            if !slot && record.valid(endpoint:true), let archiveSlot {
                                // The archive entry is the same immutable protected inode. Never
                                // duplicate a world map or write raw camera / LiDAR frames.
                                do {
                                    try JourneyBookmarks.retain(url,id:epoch,in:Self.waypointDirectory,slot:archiveSlot)
                                    self.message = "已保存沿途定位点"
                                } catch {
                                    self.message = "当前定位点已保存，沿途地图未能归档"
                                }
                            } else if !slot && archiveSlot == nil {
                                self.message = "当前定位点已保存；三处沿途场景已满"
                            }
                            completion()
                        } catch {
                            if !slot { self.available = fm.fileExists(atPath:url.path) }
                            self.failSave(id,"无法替换定位点")
                        }
                    }
                } catch {
                    DispatchQueue.main.async { self.failSave(id,"无法保存地图") }
                }
            }
        }
    }

    func nearby(epoch: UUID, recovered: String?, at position: Vector) -> Bool {
        guard selectedAvailable, let saved, saved.epoch == epoch || saved.name == recovered else { return false }
        let d = position-saved.origin
        return hypot(d.x,d.y)<12 && abs(d.z)<2.4
    }

    @discardableResult
    func restore(_ session: ARSession, completion: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard selectedAvailable, !busy, !searching else { return false }
        cancel()
        let slot = endpoint
        let archive = historyID
        selectedReturnPath=nil
        let desired=desiredGoal
        let waypoint = usingWaypoint, selectedSlot = waypointSlot
        let url = archive.map { waypoint ? JourneyBookmarks.url($0,in:Self.waypointDirectory,slot:selectedSlot) : EndpointFiles.url($0) } ?? (slot ? Checkpoint.endpointURL : Checkpoint.url)
        searching = true
        busy = true
        deadline = ProcessInfo.processInfo.systemUptime+18
        message = "对准原场景，缓慢环扫"
        let id = request
        queue.async {
            do {
                let record = try PropertyListDecoder().decode(Checkpoint.self,from:Data(contentsOf:url))
                guard archive == nil || archive == record.epoch, record.valid(endpoint:slot),!record.name.isEmpty,
                      let map = try NSKeyedUnarchiver.unarchivedObject(ofClass:ARWorldMap.self,from:record.map),
                      map.anchors.filter({ $0.name == record.name }).count == 1
                else { throw CocoaError(.fileReadCorruptFile) }
                let selection = desired?.candidatePath(epoch:record.epoch,recordedID:record.routeSampleID,
                                                       endpoint:!waypoint,origin:record.origin)
                if desired != nil && selection == nil {
                    DispatchQueue.main.async {
                        guard self.request == id,self.busy,self.searching else { return }
                        self.busy=false;self.searching=false;self.saved=nil
                        self.message="记录与地图不连续，当前位置和方向不可用"
                        completion(false)
                    }
                    return
                }
                DispatchQueue.main.async {
                    guard self.request == id, self.busy, self.searching,
                          self.endpoint == slot, self.historyID == archive, self.usingWaypoint == waypoint, self.waypointSlot == selectedSlot else { return }
                    guard archive == nil || (waypoint ? Self.hasWaypoint(record.epoch,slot:selectedSlot) : Self.hasEndpoint(record.epoch)) else {
                        self.busy = false
                        self.searching = false
                        self.saved = nil
                        self.message = "地图不可用，保留当前轨迹"
                        completion(false)
                        return
                    }
                    self.saved = record
                    self.selectedReturnPath = selection
                    let config = SceneDepth.configuration(legacyHeading:record.gravityOnly != true)
                    config.initialWorldMap = map
                    self.busy = false
                    self.runTime = ProcessInfo.processInfo.systemUptime
                    self.deadline = self.runTime+18
                    session.run(config,options:[.resetTracking,.removeExistingAnchors])
                    completion(true)
                }
            } catch {
                let exists = FileManager.default.fileExists(atPath:url.path)
                DispatchQueue.main.async {
                    guard self.request == id, self.busy, self.searching,
                          self.endpoint == slot, self.historyID == archive, self.usingWaypoint == waypoint, self.waypointSlot == selectedSlot else { return }
                    self.busy = false
                    self.searching = false
                    self.saved = nil
                    if archive == nil { self.setAvailable(exists,endpoint:slot) }
                    self.message = "地图不可用，保留当前轨迹"
                    completion(false)
                }
            }
        }
        return true
    }

    func expired(_ time: Double) -> Bool { searching && time > deadline }

    func match(_ frame: ARFrame, position: Vector, rotationSpeed: Double) -> (Checkpoint,Vector)? {
        guard searching, !busy, frame.timestamp >= runTime, frame.timestamp <= deadline,
              let saved, case .normal = frame.camera.trackingState,
              historyID == nil || historyID == saved.epoch,
              let anchor = frame.anchors.first(where:{ $0.name == saved.name }) else { gate = RouteLock(); return nil }
        let p = anchor.transform.columns.3
        let point = Vector(Double(p.x),-Double(p.z),Double(p.y))
        let checkEndpoint = endpoint && !returning
        if checkEndpoint && !RouteLock.nearEndpoint(camera:position,anchor:point) {
            gate = RouteLock()
            let hint = usingWaypoint ? "请靠近已保存的沿途定位点" : "请靠近原终点"
            if message != hint { message = hint }
            return nil
        } else if message == "请靠近原终点" || message == "请靠近已保存的沿途定位点" {
            message = "对准原场景，缓慢环扫"
        }
        let mapped = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
        guard let aligned = gate.resolve(expected:saved.name,observed:anchor.name,time:frame.timestamp,
                                         launched:runTime,normal:true,origin:saved.origin,camera:position,anchor:point,
                                         endpoint:checkEndpoint,mapped:mapped,
                                         age:ProcessInfo.processInfo.systemUptime-frame.timestamp,
                                         rotationSpeed:rotationSpeed,features:frame.rawFeaturePoints?.points.count ?? 0)
        else { return nil }
        searching = false
        resetScan()
        message = "已恢复原定位点坐标"
        return (saved,saved.origin + FrameContinuity.rotate(aligned-saved.origin,by:saved.frameYaw ?? 0))
    }

    func backtrack(_ points: [Vector], selected: Bool = false) {
        pointGoal = selected && !returning && !points.isEmpty
        route.begin(returning ? [] : points)
        target = route.target
        returning = target != nil
    }

    func rebase(_ transform: (Vector) -> Vector) {
        guard returning else { return }
        route.rebase(transform)
        target = route.target
    }

    var distanceLeft: Double { route.distanceLeft }
    var destination: Vector? { route.destination }

    func advance(_ position: Vector) {
        guard returning else { return }
        route.advance(to:position)
        if target != route.target { target = route.target }
        if route.target == nil {
            returning = false
            message = pointGoal ? "已到所选记录点" : "已回到起点"
        }
    }
}
