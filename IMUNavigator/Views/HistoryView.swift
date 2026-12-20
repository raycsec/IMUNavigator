import SwiftUI
import SQLite3
import Charts

struct HistoryView: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var body: some View {
        ArchiveList(recording:engine.isRecording, current:engine.currentArchive, finishing:engine.finishingArchives)
            .equatable()
    }
}

private struct ArchiveList: View, Equatable {
    let recording: Bool
    let current: URL?
    let finishing: Set<URL>
    @State private var files: [URL] = []

    static func == (lhs: ArchiveList, rhs: ArchiveList) -> Bool {
        lhs.recording == rhs.recording && lhs.current == rhs.current && lhs.finishing == rhs.finishing
    }

    private var visible: [URL] {
        var reserved = Set(finishing.map(\.lastPathComponent))
        if let current { reserved.insert(current.lastPathComponent) }
        return files.filter { !reserved.contains($0.lastPathComponent) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(visible, id: \.self) { url in
                    NavigationLink(destination: SessionDetailView(fileURL: url, onDeleted: { loadFiles() })) {
                        HStack {
                            Image(systemName: url.pathExtension == "json" ? "doc.text.fill" : "externaldrive.fill").foregroundColor(.blue)
                            VStack(alignment: .leading) { Text(url.deletingPathExtension().lastPathComponent).font(.headline); Text(fileSize(url: url)).font(.caption).foregroundColor(.gray) }
                        }
                    }
                }.onDelete(perform: deleteFiles)
            }.navigationTitle("轨迹库").onAppear(perform: loadFiles)
                .onChange(of:recording) { _,_ in loadFiles() }
                .onChange(of:finishing) { _,_ in loadFiles() }
        }
    }
    func loadFiles() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let urls = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.fileSizeKey]) {
            files = urls.filter { $0.pathExtension == "json" || $0.pathExtension == "sqlite" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
    }
    func deleteFiles(at offsets: IndexSet) {
        let visibleFiles = visible
        for index in offsets where visibleFiles.indices.contains(index) {
            try? FileManager.default.removeItem(at:visibleFiles[index])
        }
        loadFiles()
    }
    func fileSize(url: URL) -> String { guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attrs[.size] as? Int64 else { return "Unknown" }; return String(format: "%.2f MB", Double(size) / 1024.0 / 1024.0) }
}

struct SessionDetailView: View {
    @State var currentURL: URL; let onDeleted: () -> Void
    @State private var display = 0
    @AppStorage("recordGNSS") private var recordGNSS = true
    @State private var session: TrackingSession?
    @State private var renderPoints: [TrackingPoint] = []; @State private var chartPoints: [TrackingPoint] = []
    @State private var renderBounds = RenderBounds()
    @State private var selectedPoint: TrackingPoint?; @State private var isLoading = true
    @State private var exportOnly = false
    @State private var showRenameAlert = false; @State private var newName = ""
    @Environment(\.presentationMode) var presentationMode
    
    init(fileURL: URL, onDeleted: @escaping () -> Void) { self._currentURL = State(initialValue: fileURL); self.onDeleted = onDeleted }

    private func route(_ data: TrackingSession) -> [Vector] {
        (data.prefixPath ?? []) + data.points.map { Vector($0.x,$0.y,$0.z) }
    }
    
    var body: some View {
        VStack {
            if isLoading { ProgressView("正在读取轨迹…") }
            else if exportOnly {
                ContentUnavailableView {
                    Label("记录过大，无法整段预览",systemImage:"doc.text")
                } description: {
                    Text("JSON 或旧版数据库的单条记录超过 32 MiB。可导出完整文件查看。")
                } actions: {
                    ShareLink(item:currentURL) { Label("导出原文件",systemImage:"square.and.arrow.up") }
                }
            } else if let data = session {
                HStack { Text("里程 \(String(format: "%.1f", data.totalDistance))m").bold(); Spacer(); Text("\(data.points.count) 个预览点").foregroundColor(.gray) }.padding().glassEffect(.regular,in:.rect(cornerRadius:22)).padding(.horizontal)
                Picker("轨迹",selection:$display) {
                    Image(systemName:"cube").accessibilityLabel("三维轨迹").tag(0)
                    Image(systemName:"square.grid.2x2").accessibilityLabel("平面轨迹与选点").tag(1)
                    if recordGNSS && data.geoReference != nil { Image(systemName:"map").accessibilityLabel("地图").tag(2) }
                }.pickerStyle(.segmented).padding(.horizontal)
                if display == 2,recordGNSS,let reference = data.geoReference {
                    WorldMapView(reference:reference,points:route(data),target:nil)
                        .equatable().frame(minHeight:200,maxHeight:.infinity).padding(.horizontal)
                } else if display == 0 {
                    SpatialScene(path:route(data),hud:false)
                        .frame(minHeight:200,maxHeight:.infinity).glassEffect(.clear,in:.rect(cornerRadius:24)).padding(.horizontal)
                } else {
                    TrajectoryCanvas(points: renderPoints, bounds: renderBounds, onPointSelected: { pt in selectedPoint = pt }).frame(minHeight: 200, maxHeight: .infinity).background(Color.black.opacity(0.05)).cornerRadius(12).padding(.horizontal)
                }
                VStack(alignment: .leading) {
                    let firstTime = chartPoints.first?.timestamp ?? 0
                    if AppSettings.shared.showAltitudeChart {
                        Chart(chartPoints) { point in LineMark(x: .value("T", point.timestamp - firstTime), y: .value("A", point.z)).foregroundStyle(.blue) }.chartXAxis(.hidden).frame(height: 40)
                    }
                    if AppSettings.shared.showErrorChart {
                        Chart(chartPoints) { point in
                            let yVal = AppSettings.shared.errorChartMode == .cumulative ? point.cumulativeError : (point.instantaneousError ?? 0)
                            AreaMark(x: .value("T", point.timestamp - firstTime), y: .value("E", yVal)).foregroundStyle(.red.opacity(0.3))
                        }.chartXAxis(.hidden).frame(height: 40)
                    }
                }.padding(.horizontal)
                
                if display == 1,let pt = selectedPoint {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let meters = pt.recoveredDistance { Text(String(format:"计步补记 %.2f 米 · 无方向",meters)).foregroundStyle(.cyan) }
                            if let seconds = pt.gapSeconds { Text(String(format:"传感器断档 %.2f 秒",seconds)).foregroundStyle(.orange) }
                            Text("Point ID: \(pt.id) [\(pt.source.rawValue)]").font(.headline)
                            let t = Date(timeIntervalSince1970: pt.timestamp).formatted(date: .omitted, time: .standard)
                            Text("Time: \(t)  |  ZUPT: \(pt.isZUPTActive ? "YES" : "NO")")
                            Text(String(format: "XYZ: (%.2f, %.2f, %.2f)m", pt.x, pt.y, pt.z))
                            Text(String(format: "Spd: %.2fm/s | Res: %.3fm", pt.speed, pt.residual))
                            Divider()
                            if let lat = pt.latitude, let lon = pt.longitude { Text(String(format: "GNSS LatLon: %.5f, %.5f", lat, lon)) } else { Text("GNSS LatLon: N/A") }
                            if let gAcc = pt.gnssAccuracy, let gAlt = pt.gnssAltitude { Text(String(format: "GNSS: Acc %.1fm | Alt %.1fm", gAcc, gAlt)) } else { Text("GNSS Acc/Alt: N/A") }
                            if let bAlt = pt.barometerAltitude { Text(String(format: "Baro Alt: %.2fm", bAlt)) } else { Text("Baro: N/A") }
                            if let acc = pt.acceleration { Text(String(format: "Accel XYZ: (%.2f, %.2f, %.2f)", acc.x, acc.y, acc.z)) } else { Text("Accel: N/A") }
                        }.font(.system(.footnote, design: .monospaced)).padding().frame(maxWidth: .infinity, alignment: .leading).background(Color(UIColor.secondarySystemBackground)).cornerRadius(12).padding(.horizontal)
                    }.frame(height: 140)
                } else if display != 2 {
                    Text(display == 1 ? "点选轨迹查看记录" : "切换到二维视图可点选采样记录").font(.caption).foregroundColor(.gray).padding()
                }
            } else { Text("无法读取记录").foregroundColor(.red) }
        }
        .navigationTitle(currentURL.deletingPathExtension().lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .onChange(of:recordGNSS) { _,enabled in
            if !enabled && display == 2 { display = 0 }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button(action: { newName = currentURL.deletingPathExtension().lastPathComponent; showRenameAlert = true }) { Label("Rename", systemImage: "pencil") }
                        .disabled(isLoading)
                    ShareLink(item: currentURL) { Label("Export", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive, action: deleteFile) { Label("Delete", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }.onAppear { loadSessionDataAsync() }
        .alert("Rename File", isPresented: $showRenameAlert) { TextField("New Name", text: $newName); Button("Cancel", role: .cancel) { }; Button("Save") { let newURL = currentURL.deletingLastPathComponent().appendingPathComponent("\(newName).\(currentURL.pathExtension)"); if (try? FileManager.default.moveItem(at: currentURL, to: newURL)) != nil { currentURL = newURL; onDeleted() } } }
    }
    
    func loadSessionDataAsync() {
        isLoading = true
        exportOnly = false
        let url = currentURL
        DispatchQueue.global(qos: .userInitiated).async {
            let limit = 32 * 1024 * 1024
            var tooLarge = false
            var loadedSession: TrackingSession? = nil
            if url.pathExtension == "json" {
                if let file = try? FileHandle(forReadingFrom:url) {
                    defer { try? file.close() }
                    if let bytes = try? file.seekToEnd() {
                        tooLarge = bytes > UInt64(limit)
                        if !tooLarge {
                            try? file.seek(toOffset:0)
                            if let raw = try? file.read(upToCount:limit) {
                                loadedSession = try? JSONDecoder().decode(TrackingSession.self,from:raw)
                            }
                        }
                    }
                }
            } else if url.pathExtension == "sqlite" {
                var db: OpaquePointer?
                defer { sqlite3_close(db) }
                if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                    _ = sqlite3_limit(db,SQLITE_LIMIT_LENGTH,Int32(limit))
                    loadedSession = SessionWriter.read(db)
                    tooLarge = loadedSession == nil && sqlite3_errcode(db) == SQLITE_TOOBIG
                    var stmt: OpaquePointer?
                    defer { sqlite3_finalize(stmt) }
                    if loadedSession == nil && !tooLarge && sqlite3_prepare_v2(db, "SELECT metadata, points, distance FROM session LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
                        let status = sqlite3_step(stmt)
                        tooLarge = status == SQLITE_TOOBIG
                        if status == SQLITE_ROW, let text = sqlite3_column_text(stmt,0), let bytes = sqlite3_column_blob(stmt,1) {
                            let metaString = String(cString:text)
                            let meta = (try? JSONDecoder().decode(SessionMetadata.self, from: Data(metaString.utf8))) ?? SessionMetadata(startTime: Date(), recordingMode: "Unknown", timeInterval: 0, spaceInterval: 0, initialLatitude: nil, initialLongitude: nil, initialBarometerAlt: nil)
                            let ptsLen = sqlite3_column_bytes(stmt, 1)
                            let ptsData = Data(bytes: bytes, count: Int(ptsLen))
                            if let pts = try? JSONDecoder().decode([TrackingPoint].self, from: ptsData) {
                                let dist = sqlite3_column_double(stmt, 2)
                                loadedSession = TrackingSession(id: UUID(), metadata: meta, endTime: nil, points: pts, totalDistance: dist)
                            }
                        }
                    }
                }
            }
            
            guard var session = loadedSession else {
                let export = tooLarge
                DispatchQueue.main.async {
                    guard self.currentURL == url else { return }
                    self.session = nil
                    self.exportOnly = export
                    self.isLoading = false
                }
                return
            }
            
            var rPts: [TrackingPoint] = []; var last: TrackingPoint? = nil
            let skip = max(1,(session.points.count+4095)/4096)
            for index in stride(from:0,to:session.points.count,by:skip) {
                let p = session.preview(session.points[index])
                if let l = last {
                    let d = hypot(hypot(p.x - l.x, p.y - l.y),p.z-l.z); let a = abs(p.heading - l.heading)
                    if d > 0.2 || a > 5.0 || p.gapSeconds != nil || p.recoveredDistance != nil { rPts.append(p); last = p }
                } else { rPts.append(p); last = p }
            }
            
            if let p = session.points.last, p.id != last?.id { rPts.append(session.preview(p)) }
            let xs = rPts.map { $0.x }; let ys = rPts.map { $0.y }; let zs = rPts.map { $0.z }
            let minX = xs.min() ?? 0; let maxX = xs.max() ?? 0
            let minY = ys.min() ?? 0; let maxY = ys.max() ?? 0
            let minZ = zs.min() ?? 0; let maxZ = zs.max() ?? 0
            let bounds = RenderBounds(center: CGPoint(x: (minX + maxX)/2, y: (minY + maxY)/2), maxRange: CGFloat(max(maxX - minX, maxY - minY, 1.0)), minZ: minZ, maxZ: maxZ)
            
            let step = max(1, rPts.count / 200)
            let cPoints = stride(from: 0, to: rPts.count, by: step).map { rPts[$0] }
            
            session.points = rPts
            let preview = session
            DispatchQueue.main.async {
                guard self.currentURL == url else { return }
                self.session = preview; self.renderPoints = preview.points; self.renderBounds = bounds; self.chartPoints = cPoints; self.isLoading = false
            }
        }
    }
    func deleteFile() { try? FileManager.default.removeItem(at: currentURL); presentationMode.wrappedValue.dismiss(); onDeleted() }
}
