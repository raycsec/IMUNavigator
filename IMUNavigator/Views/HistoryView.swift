import SwiftUI
import SQLite3
import Charts

struct HistoryView: View {
    @EnvironmentObject var engine: SensorFusionEngine
    var onNavigate: (() -> Void)? = nil

    var body: some View {
        ArchiveList(engine:engine,recording:engine.isRecording,current:engine.currentArchive,
                    finishing:engine.finishingArchives,onNavigate:onNavigate).equatable()
        #if DEBUG && targetEnvironment(simulator)
        .overlay(alignment:.bottomLeading) {
            if let receipt=engine.interruptedTripProbe {
                Text(verbatim:receipt).accessibilityIdentifier("history.checkpoint.committed")
            }
        }
        #endif
    }
}

private struct ArchiveList: View, Equatable {
    let engine: SensorFusionEngine
    let recording: Bool
    let current: URL?
    let finishing: Set<URL>
    let onNavigate: (() -> Void)?
    @State private var files = [ArchiveFile]()
    @State private var actions = ArchiveDeleteInteraction<URL>()
    @State private var path = [URL]()
    @State private var listWidth: CGFloat = 0
    @State private var scrolling = false
    @AccessibilityFocusState private var confirmationFocus: URL?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refresh = 0
    @State private var ready = false
    @State private var loadGeneration: UInt64 = 0
    @State private var failure = ""
    @State private var query = ""

    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.recording == rhs.recording && lhs.current == rhs.current && lhs.finishing == rhs.finishing
    }

    private func reserved(_ url:URL) -> Bool {
        current?.lastPathComponent == url.lastPathComponent || finishing.contains { $0.lastPathComponent == url.lastPathComponent }
    }

    var body: some View {
        let visible = files.filter { !reserved($0.id) }
        NavigationStack(path:$path) {
            Group {
                if !ready { ProgressView("正在加载…") }
                else if visible.isEmpty { empty }
                else { library(visible) }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(InspectorBackground()).tint(Color.rayAccent)
            .navigationTitle("轨迹库")
            .task(id:refresh) { await load() }
            .navigationDestination(for:URL.self) { url in
                SessionDetailView(fileURL:url,onDeleted:{ refresh += 1 },onNavigate:onNavigate)
            }
            .onChange(of:recording) { _,_ in actions.reset(); refresh += 1 }
            .onChange(of:finishing) { _,_ in actions.reset(); refresh += 1 }
            .onChange(of:current) { _,_ in actions.reset() }
            .onChange(of:query) { _,_ in actions.reset() }
            .onChange(of:path) { _,_ in actions.reset() }
            .onChange(of:scene) { _,phase in if phase != .active { actions.reset() } }
            .onDisappear { actions.reset() }
            .alert("操作失败",isPresented:Binding(get:{ !failure.isEmpty },set:{ if !$0 { failure = "" } })) {
                Button("知道了",role:.cancel) {}
            } message: { Text(failure) }

        }
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing:24) {
                Image(systemName:recording ? "record.circle" : "map.fill")
                    .font(.system(size:34,weight:.regular)).symbolRenderingMode(.monochrome).foregroundStyle(Color.rayAccent)
                    .accessibilityHidden(true)
                Text(L(recording ? "正在记录" : finishing.isEmpty ? "暂无轨迹" : "正在保存"))
                    .font(.title2.bold())
                legacyReturn
                if let onNavigate {
                    Button(action:onNavigate) {
                        Label(L(recording ? "返回导航" : "前往导航"),systemImage:"location.fill")
                            .padding(.horizontal,10).frame(minHeight:30).fontWeight(.medium)
                    }.raySecondary().controlSize(.regular)
                }
            }.padding(.horizontal,20).padding(.vertical,58).frame(maxWidth:.infinity)
        }.refreshable { await load() }
    }

    private var legacyReturn: some View {
        StoredReturn(engine:engine,map:engine.localization,onNavigate:onNavigate)
    }

    private func library(_ visible:[ArchiveFile]) -> some View {
        let matching = query.isEmpty ? visible : visible.filter {
            let label = ($0.name ?? "")+" "+$0.format+" "+$0.date.formatted(date:.numeric,time:.shortened)
            return label.localizedCaseInsensitiveContains(query)
        }
        let bytes = visible.reduce(Int64.zero) { $0 + Int64($1.size) }
        return List {
            Section {
                HStack {
                    Label(visible.count == 1 ? L("1 条轨迹") : LF("%lld 条轨迹",Int64(visible.count)),systemImage:"map").foregroundStyle(Color.rayAccent)
                        .accessibilityIdentifier("history.library.count")
                        #if DEBUG && targetEnvironment(simulator)
                        .accessibilityValue(Text(verbatim:String(visible.count)))
                        #endif
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)).monospacedDigit()
                        .accessibilityIdentifier("history.library.bytes")
                        #if DEBUG && targetEnvironment(simulator)
                        .accessibilityValue(Text(verbatim:String(bytes)))
                        #endif
                }.font(.headline)
                if recording || !finishing.isEmpty {
                    Label(L(recording ? "正在记录" : "正在保存"),systemImage:"clock")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.listRowBackground(Color.rayCard)
            legacyReturn.listRowBackground(Color.rayCard)
            if matching.isEmpty {
                ContentUnavailableView.search(text:query)
            } else {
                Section {
                    ForEach(matching) { file in interactiveRow(file) }
                }.listRowBackground(Color.rayCard)
            }
        }
        .scrollContentBackground(.hidden)
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { listWidth = $0 }
        .onScrollPhaseChange { _,phase in
            scrolling = phase == .interacting || phase == .decelerating || phase == .animating
        }
        .onScrollGeometryChange(for:CGFloat.self) { $0.contentOffset.y } action: { previous, next in
            if scrolling, previous != next, actions.phase != .closed { actions.reset() }
        }
        .searchable(text:$query,prompt:"搜索名称、日期或格式")
        .refreshable { await load() }
    }

    @ViewBuilder
    private func interactiveRow(_ file:ArchiveFile) -> some View {
        let id = file.id
        let confirmation = actions.confirmation(for:id)
        HStack(spacing:8) {
            if confirmation == nil {
                ArchiveOpenControl(file:file,activate:{
                    if actions.phase != .closed { actions.reset() }
                    else { path.append(id) }
                },reveal:{ actions.reveal(id) },arm:{ actions.arm(id) })
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .onKeyPress(.delete) { actions.arm(id); return .handled }
            }
            if let confirmation {
                Button(role:.destructive) {
                    if actions.confirm(confirmation) == id { deleteClaimed(file) }
                } label: {
                    Label("确认删除",systemImage:"trash").font(.body.weight(.semibold))
                        .frame(maxWidth:.infinity,minHeight:44)
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .accessibilityLabel(Text(verbatim:L("确认删除")+" · "+archiveDescription(file)))
                .accessibilityHint(Text("永久删除这条轨迹？"))
                .accessibilityFocused($confirmationFocus,equals:id)
                .onAppear { confirmationFocus = id }
                .accessibilityIdentifier("history.row.confirmDelete")
                Button("取消",role:.cancel) { actions.reset() }
                    .buttonStyle(.bordered).frame(minHeight:44)
                    .accessibilityIdentifier("history.row.cancelDelete")
            } else if actions.phase == .revealed(id) {
                ShareLink(item:id) {
                    trayLabel("导出",symbol:"square.and.arrow.up",color:.rayAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("导出")).accessibilityIdentifier("history.row.export")
                Button(role:.destructive) { if actions.phase == .revealed(id) { actions.arm(id) } } label: {
                    trayLabel("删除",symbol:"trash",color:.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("删除")).accessibilityIdentifier("history.row.delete")
            } else {
                // A standard focusable button opens the same tray without requiring a
                // swipe or a custom VoiceOver action. Its first activation never deletes.
                Button { actions.reveal(id) } label: {
                    Image(systemName:"ellipsis.circle")
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim:L("显示操作")+" · "+archiveDescription(file)))
                .accessibilityIdentifier("history.row.actions."+id.lastPathComponent)
            }
        }
        .frame(maxWidth:.infinity,minHeight:52)
        .disabled(actions.inFlight.contains(id))
        .contentShape(Rectangle())
        .gesture(ArchiveSwipeGesture(id:id,width:Double(listWidth),isRTL:direction == .rightToLeft,begin:{ actions.begin(id) },ended:{ touch,dx,dy,width in
            if actions.end(touch,id:id,leading:dx,cross:dy,width:width) != nil { deleteClaimed(file) }
        }))
        .animation(reduceMotion ? nil : .easeOut(duration:0.16),value:actions.phase)
        .onKeyPress(.escape) {
            guard actions.active(id) else { return .ignored }
            actions.reset(); return .handled
        }
        .onDisappear { if actions.active(id) { actions.reset() } }
    }

    private func archiveDescription(_ file:ArchiveFile) -> String {
        (file.name ?? file.date.formatted(date:.numeric,time:.standard))+" · "+file.format
    }

    private func trayLabel(_ title:LocalizedStringKey,symbol:String,color:Color) -> some View {
        VStack(spacing:2) {
            Image(systemName:symbol).font(.body.weight(.semibold))
                .frame(minWidth:36,minHeight:36).background(color.opacity(0.16),in:Circle())
            Text(title).font(.caption2).lineLimit(1)
        }
        .foregroundStyle(color).frame(minWidth:44,minHeight:48)
        .contentShape(Rectangle())
    }

    /// Called exclusively after the state machine has consumed this exact row.
    private func deleteClaimed(_ file:ArchiveFile) {
        guard actions.inFlight.contains(file.id) else { return }
        let id = file.id
        guard scene == .active, files.contains(file), !reserved(id),
              engine.currentArchive?.lastPathComponent != id.lastPathComponent,
              !engine.finishingArchives.contains(where:{ $0.lastPathComponent == id.lastPathComponent }) else {
            actions.finish(id); return
        }
        loadGeneration &+= 1
        Task { @MainActor in
            defer { actions.finish(id); refresh += 1 }
            do {
                try await ArchiveFile.delete(id,expected:file)
                files.removeAll { $0.id == id }
            } catch { failure = error.localizedDescription }
        }
    }

    private func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        actions.reset()
        do {
            let (updated,unreadable) = try await Task.detached(priority:.utility) {
                let failed = try SessionWriter.recoverArchives(in:.documentsDirectory)
                return (try ArchiveFile.read(in:.documentsDirectory),failed)
            }.value
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if updated != files { actions.reset() }
            files = updated
            if unreadable>0 { failure=L("部分未完成的记录无法恢复，原文件已保留。") }
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            failure = error.localizedDescription
        }
        ready = true
    }
}


private struct StoredReturn: View {
    let engine: SensorFusionEngine
    @ObservedObject var map: Relocalization
    let onNavigate: (() -> Void)?

    var body: some View {
        if (map.endpointAvailable || map.available) && !engine.isRecording {
            VStack(alignment:.leading,spacing:5) {
                Button {
                    engine.startReturnFromCheckpoint()
                    onNavigate?()
                } label: {
                    Label(L(map.endpointAvailable ? "从旧版终点回溯" : "从定位点回溯"),systemImage:"arrow.uturn.left")
                }.raySecondary().disabled(engine.transit || map.busy)
                Text("独立定位点仅用于原保存点附近。要从途中自动匹配，请打开对应行程。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SessionDetailView: View {
    @EnvironmentObject private var engine: SensorFusionEngine
    let onNavigate: (() -> Void)?
    @State private var slots = [Int]()
    @State private var goalSamples = PersonalRouteSamples([])
    @State private var goalIndex:Int?
    @State private var showGoal = false
    private var waypointStored: Bool { !slots.isEmpty }
    @State private var mapStored = false
    @State private var archiveID: UUID?
    @State private var confirmAlignment = false
    @State private var currentURL: URL
    let onDeleted: () -> Void
    @State private var display = 0
    @AppStorage("recordGNSS") private var recordGNSS = true
    @AppStorage("sceneHUD") private var hud = false
    @AppStorage("showAltitudeChart") private var altitude = true
    @AppStorage("showErrorChart") private var errorChart = true
    @AppStorage("showResidualChart") private var residual = true
    @State private var savedScene: CloudSnapshot?
    @State private var loadedSceneRequest: SceneRequest?
    @State private var geographicFrame: ReviewRigidFrame?
    @State private var geographicRoute = [Vector]()
    private var plotFrame: ReviewRigidFrame? { recordGNSS ? geographicFrame : nil }
    private struct SceneRequest: Hashable {
        let id: UUID
        let endpoint: Bool
        let slots: [Int]
        let through: Int?
        let shift: SIMD3<Double>?
        let rebaseYaw: Double?
        let plot: ReviewRigidFrame?
    }
    private var sceneRequest: SceneRequest? {
        guard display == 0, !isLoading, let id = session?.id else { return nil }
        return SceneRequest(id:id,endpoint:mapStored,slots:slots,through:session?.rebase?.lastID,
                            shift:session?.rebase?.shift,rebaseYaw:session?.rebase?.yaw,plot:plotFrame)
    }
    @State private var session: TrackingSession?
    @State private var chartPoints: [TrackingPoint] = []
    @State private var renderBounds = RenderBounds()
    @State private var route = [Vector]()
    @State private var mapSnapshot = TripMapSnapshot()
    @State private var selectedPoint: TrackingPoint?
    @State private var isLoading = true
    @State private var requested = false
    @State private var exportOnly = false
    @State private var showRenameAlert = false
    private enum Removal {
        case archive(ArchiveFile)
        case waypoint(UUID, Int)
        case endpoint(UUID)

        var title: LocalizedStringKey {
            switch self {
            case .archive: "永久删除这条轨迹？"
            case .waypoint: "移除沿途定位点？"
            case .endpoint: "删除终点地图？"
            }
        }
    }
    @State private var revision: ArchiveFile?
    @State private var removal: Removal?
    @State private var showCharts = false
    @State private var showReplay = false
    @State private var newName = ""
    @State private var failure = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var sizeClass

    init(fileURL:URL,onDeleted:@escaping () -> Void,onNavigate:(() -> Void)? = nil) {
        self.onNavigate = onNavigate
        _currentURL = State(initialValue:fileURL)
        self.onDeleted = onDeleted
    }

    private var content: some View {
        Group {
            if isLoading { ProgressView("正在加载…") }
            else if ArchiveFile.legacyPartial(currentURL) && session==nil {
                ContentUnavailableView {
                    Label("旧版未完成记录",systemImage:"doc.text")
                } description: {
                    Text("没有可验证的检查点。可导出原文件，但不能补造里程或结束时间。")
                } actions: {
                    ShareLink(item:currentURL) { Label("导出原文件",systemImage:"square.and.arrow.up") }
                }
            } else if exportOnly {
                ContentUnavailableView {
                    Label("记录超过 32 MiB",systemImage:"doc.text")
                } actions: {
                    Text("无法核验原始记录点，自动回溯不可用。")
                    ShareLink(item:currentURL) { Label("导出原文件",systemImage:"square.and.arrow.up") }
                }
            } else if let data = session {
                preview(data)
            } else {
                ContentUnavailableView("无法读取轨迹",systemImage:"exclamationmark.triangle")
            }
        }
    }

    private var headerContent: some View {
        content
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(InspectorBackground()).tint(Color.rayAccent)
        .navigationTitle(ArchiveFile.title(currentURL) ?? session?.metadata.startTime.formatted(date:.numeric,time:.shortened) ?? L("轨迹详情"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:recordGNSS) { _,enabled in if !enabled && display == 2 { display = 0 } }
        .task(id:sceneRequest) {
            savedScene = nil
            loadedSceneRequest = nil
            guard let request = sceneRequest else { return }
            if request.endpoint || !request.slots.isEmpty {
                let rebase = session?.rebase
                let worker = Task.detached(priority:.utility) {
                    Relocalization.savedScenePreview(request.id,rebase:rebase,plot:request.plot)
                }
                let snapshot = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, sceneRequest == request else { return }
                savedScene = snapshot
            }
            loadedSceneRequest = request
        }
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) { actions }
        }
        .onAppear {
            guard !requested else { return }
            requested = true
            loadSessionDataAsync()
        }
    }

    private var editPrompts: some View {
        headerContent
        .alert("重命名轨迹",isPresented:$showRenameAlert) {
            TextField("新名称",text:$newName)
            Button("取消",role:.cancel) {}
            Button("保存") { rename() }
        }
        .alert(removal?.title ?? "删除",isPresented:Binding(
            get:{ removal != nil },set:{ if !$0 { removal = nil } }
        ),presenting:removal) { target in
            Button("删除",role:.destructive) { remove(target) }
            Button("取消",role:.cancel) {}
        }
        .alert("操作失败",isPresented:Binding(get:{ !failure.isEmpty },set:{ if !$0 { failure = "" } })) {
            Button("知道了",role:.cancel) {}
        } message: { Text(failure) }
    }

    private var returnPrompts: some View {
        editPrompts
        .alert("手动对齐终点",isPresented:$confirmAlignment) {
            Button("取消",role:.cancel) {}
            Button("已对准，开始") { retrace(manual:true) }
        } message: { Text("站在这条轨迹的终点，将手机朝向返程第一段。位置和方向为估算值。") }
    }

    /// Menu commands snapshot the indicated target; never infer it from a newer selection.
    private func remove(_ target: Removal) {
        switch target {
        case .archive(let selected):
            let url = selected.id
            guard selected == revision, url == currentURL,
                  engine.currentArchive?.lastPathComponent != url.lastPathComponent,
                  !engine.finishingArchives.contains(where:{ $0.lastPathComponent == url.lastPathComponent }) else { return }
            Task {
                do {
                    try await ArchiveFile.delete(url,expected:selected)
                    dismiss()
                    onDeleted()
                } catch { failure = error.localizedDescription }
            }
        case let .waypoint(id,slot):
            guard archiveID == id, slots.contains(slot), !engine.isRecording else { return }
            do {
                try Relocalization.removeWaypoint(id,slot:slot)
                slots = Relocalization.waypointSlots(id)
            } catch { failure = error.localizedDescription }
        case .endpoint(let id):
            guard archiveID == id, mapStored, !engine.isRecording else { return }
            Relocalization.removeEndpoint(id)
            mapStored = Relocalization.hasEndpoint(id)
        }
    }

    var body: some View {
        returnPrompts
        .sheet(isPresented:$showReplay) {
            if let session {
                TripReplaySheet(samples:session.points.map { TripReplayPlan.Sample(p:Vector($0.x,$0.y,$0.z),
                                     breakBefore:$0.startsNewSegment) })
            }
        }
        .sheet(isPresented:$showGoal) {
            HistoryDestinationSheet(samples:goalSamples,selected:goalIndex,hasMap:mapStored || waypointStored) { goalIndex=$0 }
                .presentationDetents([.medium,.large])
        }
        .sheet(item:$selectedPoint) { point in
            HistoryPointInspector(point:point)
                .safeAreaInset(edge:.bottom) {
                    Button {
                        let source=goalSamples,id=point.id,url=currentURL
                        Task {
                            let i=await Task.detached(priority:.userInitiated) { source.index(forID:id) }.value
                            guard currentURL==url,selectedPoint?.id==id else { return }
                            selectedPoint=nil
                            if let i { goalIndex=i } else { failure=L("无法读取这个记录点") }
                        }
                    } label: { Label("设为返回目的地",systemImage:"flag") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("history.goal.fromPoint")
                }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented:$showCharts) {
            ScrollView { NavigationCharts(points:chartPoints).padding().padding(.top,8) }
                .background(InspectorBackground()).presentationDetents([.medium,.large])
                .presentationDragIndicator(.visible)
        }
    }

    private var actions: some View {
        Menu {
            Button("历史回放",systemImage:"play.rectangle") { showReplay = true }
                .disabled((session?.points.count ?? 0)<2).accessibilityIdentifier("history.movie.open")
            ForEach(slots,id:\.self) { slot in
                Button(role:.destructive) {
                    if let id = archiveID { removal = .waypoint(id,slot) }
                } label:{
                    Label(LF("移除沿途定位点 %d",Int32(slot+1)),systemImage:"trash")
                }.disabled(engine.isRecording)
            }
            if mapStored {
                if route.count>=2 {
                    Button("手动对齐终点",systemImage:"scope") { confirmAlignment = true }
                        .disabled(engine.isRecording || engine.transit || goalIndex != nil)
                }
                Button("删除终点地图",systemImage:"trash",role:.destructive) {
                    if let id = archiveID { removal = .endpoint(id) }
                }
                    .disabled(engine.isRecording)
            }
            Button {
                newName = ArchiveFile.title(currentURL) ?? ""
                showRenameAlert = true
            } label: { Label("重命名",systemImage:"pencil") }.disabled(ArchiveFile.legacyPartial(currentURL))
            ShareLink(item:currentURL) { Label("导出原文件",systemImage:"square.and.arrow.up") }
            Button(role:.destructive) {
                if let revision { removal = .archive(revision) }
            } label: { Label("删除",systemImage:"trash") }
            .disabled(revision == nil)
        } label: {
            Image(systemName:"ellipsis.circle")
        }.disabled(isLoading).accessibilityLabel("管理轨迹").accessibilityIdentifier("history.manage")
    }

    @ViewBuilder private var waypointButton: some View {
        if slots.count>1 {
            Menu {
                ForEach(slots,id:\.self) { slot in
                    Button(LF("沿途定位点 %d",Int32(slot+1))) { retrace(manual:false,waypoint:true,slot:slot) }
                }
            } label: { Label("优先扫描的沿途场景",systemImage:"viewfinder") }
            .raySecondary().accessibilityIdentifier("history.retrace.waypoints")
        } else if let slot=slots.first {
            Button { retrace(manual:false,waypoint:true,slot:slot) } label: {
                Label("从沿途定位点回溯",systemImage:"mappin.and.ellipse")
                    .frame(maxWidth:.infinity,minHeight:26)
            }.raySecondary().accessibilityIdentifier("history.retrace.waypoint")
        }
    }

    private var goalButton: some View {
        Button { showGoal=true } label:{
            Label(goalIndex.map { LF("目的地 #%d · 当前位置未确认",Int32($0+1)) } ?? L("选择返回目的地"),systemImage:"flag")
                .font(.subheadline).frame(maxWidth:.infinity,minHeight:24)
        }.buttonStyle(.bordered).accessibilityIdentifier("history.goal.pick")
    }

    private func returnButton(compact:Bool) -> some View {
        let auto=mapStored || waypointStored
        return Button {
            if engine.isRecording { failure = L("请先结束当前记录") }
            else if engine.transit { failure = L("乘车时无法步行回溯") }
            else if auto { retrace(manual:false) }
            else if goalIndex != nil { failure = L("当前位置未定位，不能开始所选目的地指引") }
            else { confirmAlignment = true }
        } label: {
            Label(L(auto ? "自动定位并回溯" : goalIndex != nil ? "当前位置未定位" : "手动对齐并回溯"),systemImage:auto ? "viewfinder" : "scope")
                .font(.headline).foregroundStyle(Color.rayInk).frame(maxWidth:.infinity,minHeight:compact ? 26 : 36)
        }.rayPrimary().accessibilityIdentifier("history.retrace")
    }

    private func retrace(manual: Bool, waypoint: Bool = false,slot:Int = 0) {
        guard !engine.isRecording else { failure = L("请先结束当前记录"); return }
        guard !engine.transit else { failure = L("乘车时无法步行回溯"); return }
        let goal = archiveID.flatMap { id in goalIndex.map { PersonalRouteGoal(archive:id,samples:goalSamples,index:$0,rebaseThrough:session?.rebase?.lastID) } }
        if manual {
            guard goal == nil else { failure=L("当前位置未定位，不能开始所选目的地指引");return }
            engine.startManualReturn(route)
        } else {
            guard let id=archiveID else { failure=L("当前位置未定位，不能开始所选目的地指引");return }
            // A user's preferred slot changes only search order, not evidence.
            engine.startReturnFromCheckpoint(historyID:id,waypoint:waypoint,slot:slot,goal:goal,samples:goalSamples,rebaseThrough:session?.rebase?.lastID)
        }
        guard engine.isRecording else {
            failure = engine.archiveError ?? L("无法开始记录")
            return
        }
        dismiss()
        onNavigate?()
    }

    private func preview(_ data:TrackingSession) -> some View {
        let compact = sizeClass == .compact
        return VStack(spacing:compact ? 5 : 12) {
            if data.endTime==nil {
                Text(LF("无结束时间 · %lld 个原始记录点",Int64(goalSamples.count)))
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("history.noEnd")
                    #if DEBUG && targetEnvironment(simulator)
                    // The UUID decoded from the reopened archive (not its name).
                    .accessibilityValue(Text(verbatim:data.id.uuidString))
                    #endif
            }
            if !compact {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(String(format:"%.1f m",data.totalDistance)).font(.title2.weight(.semibold))
                        Text(data.points.count == 1 ? L("1 个预览点") : LF("%lld 个预览点",Int64(data.points.count))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if altitude || errorChart || residual {
                        Button { showCharts = true } label: {
                            Label("曲线",systemImage:"chart.xyaxis.line")
                        }.buttonStyle(.glass)
                    }
                }.monospacedDigit()
            }
            HStack(spacing:12) {
                if compact { Text(String(format:"%.1f m",data.totalDistance)).font(.subheadline.monospacedDigit()) }
                Picker("轨迹视图",selection:$display) {
                    Text("三维").tag(0)
                    Text("平面").tag(1)
                    if recordGNSS { Text("地图").tag(2) }
                }.pickerStyle(.segmented)
                if compact && (altitude || errorChart || residual) {
                    Button { showCharts = true } label: {
                        Image(systemName:"chart.xyaxis.line")
                    }.buttonStyle(.glass).accessibilityLabel("显示曲线")
                }
            }
            Group {
                if display == 2,recordGNSS {
                    WorldMapView(data:mapSnapshot)
                } else if display == 0 {
                    VStack(spacing:0) {
                        // Keep manual return, goals, chart data and raw export in their
                        // recorded coordinates. Only the orbit and its generated grid change.
                        let ready = loadedSceneRequest != nil && loadedSceneRequest == sceneRequest
                        OrbitPanel(path:plotFrame == nil ? route : geographicRoute,hud:hud,destination:nil,
                                   memory:ready ? savedScene : nil)
                        if ready {
                            Text(verbatim:savedScene.map { LF("历史地图特征点 %lld",Int64($0.points.count)) } ?? L("仅轨迹：无可用历史点云"))
                                .font(.caption2).foregroundStyle(.secondary)
                                .accessibilityIdentifier("history.cloud.source")
                            Text(verbatim:L(plotFrame == nil ? "本地场景坐标（未定地理方向）" : "本地米制坐标（已按地理北向定轴）"))
                                .font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("history.cloud.axes")
                        }
                    }
                } else {
                    TrajectoryCanvas(points:data.points,bounds:renderBounds,onPointSelected:{ selectedPoint = $0 },
                                     previous:data.prefixPath ?? [],northAngle:-(plotFrame?.yaw ?? 0),hasGeographicAxes:plotFrame != nil)
                        .padding(.horizontal,6)
                }
            }
            .frame(minWidth:0,maxWidth:.infinity,minHeight:0,maxHeight:.infinity)
            .background(Color.rayCard).clipShape(.rect(cornerRadius:20))
            if mapStored || waypointStored {
                Text("自动匹配会使用前台相机；请留在原地，缓慢环扫同一处固定场景。").font(.caption).foregroundStyle(.secondary)
            }
            if !goalSamples.isEmpty { goalButton }
            if mapStored || waypointStored || route.count>=2 { returnButton(compact:compact) }
            if waypointStored { waypointButton }
        }.padding(.horizontal,14).padding(.vertical,compact ? 2 : 10)
    }

    private func rename() {
        let name = newName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,!name.hasPrefix("."),!name.contains("/"),!name.contains(":"),
              name.rangeOfCharacter(from:.controlCharacters) == nil else {
            failure = L("名称不能含斜杠、冒号或以点开头。")
            return
        }
        let destination = currentURL.deletingLastPathComponent().appendingPathComponent(name,isDirectory:false)
            .appendingPathExtension(currentURL.pathExtension)
        guard destination != currentURL else { return }
        do {
            try FileManager.default.moveItem(at:currentURL,to:destination)
            currentURL = destination
            goalIndex = nil
            loadSessionDataAsync()
            onDeleted()
        } catch { failure = error.localizedDescription }
    }

    private func loadSessionDataAsync() {
        isLoading = true
        revision = nil
        exportOnly = false
        let url = currentURL
        DispatchQueue.global(qos: .userInitiated).async {
            let opened = try? ArchiveFile.revision(at:url)
            let limit = 32 * 1024 * 1024
            var tooLarge = false
            var pages=[SessionWriter.SamplePage]()
            var mapData = TripMapArchive()
            var speedTransitions = TripSpeedTransitions<TrackingPoint>()
            func observeOriginal(_ point:TrackingPoint) {
                mapData.observeSaved(point)
                speedTransitions.observe(point,id:point.id,available:point.groundSpeedAvailable,speed:point.speed)
            }
            var loadedSession: TrackingSession? = nil
            if url.pathExtension == "json" || ArchiveFile.legacyPartial(url) {
                if let file = try? FileHandle(forReadingFrom:url) {
                    defer { try? file.close() }
                    if let bytes = try? file.seekToEnd() {
                        tooLarge = bytes > UInt64(limit)
                        if !tooLarge {
                            try? file.seek(toOffset:0)
                            if let raw = try? file.read(upToCount:limit) {
                                loadedSession = try? JSONDecoder().decode(TrackingSession.self,from:raw)
                                if ArchiveFile.legacyPartial(url) {
                                    // 426 might have completed the footer but not yet renamed the file.
                                    // Read it in place only if identity and a real end time are provable.
                                    let stem=url.deletingPathExtension().deletingPathExtension().lastPathComponent
                                    if loadedSession?.endTime==nil || loadedSession?.id.uuidString != stem.split(separator:"_").last.map(String.init) {
                                        loadedSession=nil
                                    }
                                }
                            }
                        }
                    }
                }
            } else if url.pathExtension == "sqlite" {
                var db: OpaquePointer?
                defer { sqlite3_close(db) }
                if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                    _ = sqlite3_limit(db,SQLITE_LIMIT_LENGTH,Int32(limit))
                    loadedSession = SessionWriter.read(db,onPoint:observeOriginal,onPage:{ pages.append($0) })
                    tooLarge = loadedSession == nil && sqlite3_errcode(db) == SQLITE_TOOBIG
                    if loadedSession == nil { pages = []; mapData=TripMapArchive(); speedTransitions=TripSpeedTransitions() }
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
                let id = export ? SessionWriter.archiveID(at:url) : nil
                let saved = id.map { Relocalization.hasEndpoint($0) } ?? false
                let availableSlots = id.map(Relocalization.waypointSlots) ?? []
                DispatchQueue.main.async {
                    guard self.currentURL == url else { return }
                    self.revision = opened
                    self.session = nil
                    self.archiveID = id
                    self.mapStored = saved
                    self.slots = availableSlots
                    self.exportOnly = export
                    self.isLoading = false
                }
                return
            }

            if pages.isEmpty { for point in session.points { observeOriginal(point) } }
            var rPts: [TrackingPoint] = []; var last: TrackingPoint? = nil
            let skip = max(1,(session.points.count+4095)/4096)
            for index in stride(from:0,to:session.points.count,by:skip) {
                let p = session.preview(session.points[index])
                if let l = last {
                    let d = hypot(hypot(p.x - l.x, p.y - l.y),p.z-l.z); let a = abs(p.heading - l.heading)
                    if d > 0.2 || a > 5.0 || p.startsNewSegment { rPts.append(p); last = p }
                } else { rPts.append(p); last = p }
            }

            if let p = session.points.last, p.id != last?.id { rPts.append(session.preview(p)) }
            let geometricIDs=Set(rPts.map(\.id))
            rPts = speedTransitions.including(rPts,id: { $0.id }).map { point in
                geometricIDs.contains(point.id) ? point : session.preview(point)
            }
            let xs = rPts.map { $0.x }; let ys = rPts.map { $0.y }; let zs = rPts.map { $0.z }
            let minX = xs.min() ?? 0; let maxX = xs.max() ?? 0
            let minY = ys.min() ?? 0; let maxY = ys.max() ?? 0
            let minZ = zs.min() ?? 0; let maxZ = zs.max() ?? 0
            let bounds = RenderBounds(center: CGPoint(x: (minX + maxX)/2, y: (minY + maxY)/2), maxRange: CGFloat(max(hypot(maxX - minX,maxY - minY),1.0)), minZ: minZ, maxZ: maxZ)

            let step = max(1,(rPts.count+199)/200)
            var samples = stride(from:0,to:rPts.count,by:step).map { rPts[$0] }
            if let last = rPts.last,last.id != samples.last?.id { samples.append(last) }
            let cPoints = samples
            let route = (session.prefixPath ?? []) + rPts.map { Vector($0.x,$0.y,$0.z) }

            let reference=session.geoReference
            let plot=ReviewRigidFrame.geographicPlot(aligned:reference?.aligned == true,
                            sessionYaw:reference?.sessionYaw,accuracy:reference?.accuracy)
            let geographicRoute=plot.map { route.map($0.apply) } ?? []
            // Retain only the few fields needed for a selectable point. The
            // plotted preview remains bounded, but does not limit selection.
            let selectable = !pages.isEmpty ? SessionWriter.samples(in:url,pages:pages,id:session.id,rebase:session.rebase) : PersonalRouteSamples(session.points.map { raw -> PersonalRouteGoal.Sample in
                let p=session.preview(raw)
                return .init(id:p.id,point:Vector(p.x,p.y,p.z),gapBefore:p.startsNewSegment,visual:p.source == .arkitVIO && p.slamConfidence == "Normal")
            })
            let observations = mapData.snapshot(reference:session.geoReference,rebase:session.rebase)
            session.points = rPts
            let preview = session
            let saved = Relocalization.hasEndpoint(session.id)
            let availableSlots = Relocalization.waypointSlots(session.id)
            DispatchQueue.main.async {
                guard self.currentURL == url else { return }
                self.revision = opened
                self.goalSamples=selectable
                self.mapSnapshot = observations
                self.archiveID = preview.id
                self.mapStored = saved
                self.slots = availableSlots
                self.geographicFrame=plot; self.geographicRoute=geographicRoute
                self.session = preview; self.route = route; self.renderBounds = bounds; self.chartPoints = cPoints; self.isLoading = false
            }
        }
    }
}


private struct HistoryPointInspector: View {
    let point: TrackingPoint
    @AppStorage("recordGNSS") private var gnss = true

    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                HStack {
                    Label(LF("采样点 %lld", Int64(point.id)),systemImage:"scope").font(.headline)
                    Spacer()
                    Text(Date(timeIntervalSince1970:point.timestamp),format:.dateTime.hour().minute().second())
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.top,8)
                if let meters = point.recoveredDistance {
                    Label(LF("计步补记 %.2f m · 无方向",meters),systemImage:"figure.walk")
                        .foregroundStyle(Color.rayAccent)
                }
                if let seconds = point.gapSeconds {
                    Label(LF("传感器断档 %.2f s",seconds),systemImage:"clock")
                        .foregroundStyle(Color.rayWarm)
                }
                InstrumentCard(title:"运动状态",icon:"location.north.line") {
                    LabeledContent("定位来源",value:point.source.rawValue)
                    LabeledContent("零速修正",value:L(point.isZUPTActive ? "已触发" : "未触发"))
                    LabeledContent("位置 · m",value:String(format:"%.2f, %.2f, %.2f",point.x,point.y,point.z))
                    LabeledContent("航向",value:point.displayedHeading.map { String(format:"%.1f°",$0) } ?? L("方向不可用"))
                    LabeledContent {
                        Text(point.recordedSpeed.map { String(format:"%.2f m/s",$0) } ?? "—")
                    } label: {
                        Text(L(point.groundSpeedAvailable == nil ? "旧版记录速度" : "记录地速"))
                    }
                    if let source = point.groundSpeedSource {
                        LabeledContent("测速依据",value:L(source))
                    }
                    LabeledContent("速度残差",value:String(format:"%.3f m/s",point.residual))
                }
                InstrumentCard(title:"传感器观测",icon:"waveform.path") {
                    if gnss {
                        if let lat = point.latitude,let lon = point.longitude {
                            LabeledContent("经纬度",value:String(format:"%.5f, %.5f",lon,lat))
                        } else { LabeledContent("经纬度",value:"—") }
                        LabeledContent("水平精度",value:meters(point.gnssAccuracy))
                        LabeledContent("GNSS 海拔",value:meters(point.gnssAltitude))
                    }
                    LabeledContent("气压高度",value:meters(point.barometerAltitude))
                    LabeledContent("加速度 · g",value:vector(point.acceleration))
                    LabeledContent("角速度 · rad/s",value:vector(point.rotationRate))
                }
            }.font(.subheadline.monospacedDigit()).padding()
        }.background(InspectorBackground())
    }

    private func meters(_ value:Double?) -> String {
        value.map { String(format:"%.2f m",$0) } ?? "—"
    }

    private func vector(_ value:Vector?) -> String {
        value.map { String(format:"%.2f, %.2f, %.2f",$0.x,$0.y,$0.z) } ?? "—"
    }
}

struct NavigationCharts: View {
    let points: [TrackingPoint]
    @AppStorage("showAltitudeChart") private var altitude = true
    @AppStorage("showErrorChart") private var errorChart = true
    @AppStorage("showResidualChart") private var residual = true
    @AppStorage("errorChartMode") private var mode: ErrorChartMode = .cumulative

    var body: some View {
        let first = points.first?.timestamp ?? 0
        VStack(spacing:16) {
            if altitude {
                InstrumentCard(title:"相对高度 · m",icon:"mountain.2") {
                    Chart(points) { point in
                        LineMark(x:.value(L("秒"),point.timestamp-first),y:.value(L("高度"),point.z))
                            .foregroundStyle(Color.rayAccent)
                    }.chartXAxisLabel(L("秒")).frame(height:140)
                }
            }
            if errorChart {
                InstrumentCard(title:mode == .cumulative ? "累计位置不确定度 · m" : "近一秒位置不确定度 · m",
                               icon:"chart.xyaxis.line") {
                    let seconds = L("秒")
                    let estimate = L("误差估计")
                    Chart(points) { point in
                        if let value = mode == .cumulative ? Optional(point.cumulativeError) : point.instantaneousError {
                            AreaMark(x:.value(seconds,point.timestamp-first),y:.value(estimate,value))
                                .foregroundStyle(Color.rayAccent.opacity(0.18))
                            LineMark(x:.value(seconds,point.timestamp-first),y:.value(estimate,value))
                                .foregroundStyle(Color.rayAccent)
                        }
                    }.chartXAxisLabel(L("秒")).frame(height:140)
                    if mode == .cumulative {
                        Text("这是本次行程的位置不确定度估算（米），不是车速或实测偏差。停车不会消除此前累积的不确定度。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if residual {
                InstrumentCard(title:"速度残差 · m/s",icon:"waveform.path") {
                    Chart(points) { point in
                        LineMark(x:.value(L("秒"),point.timestamp-first),y:.value(L("速度残差"),point.residual))
                            .foregroundStyle(Color.rayAccent)
                    }.chartXAxisLabel(L("秒")).frame(height:112)
                }
                if points.contains(where:{ $0.accResidual != nil }) {
                    InstrumentCard(title:"加速度残差 · m/s²",icon:"waveform") {
                        Chart(points) { point in
                            if let a = point.accResidual {
                                LineMark(x:.value(L("秒"),point.timestamp-first),y:.value(L("加速度残差"),a))
                                    .foregroundStyle(Color.rayAccent)
                            }
                        }.chartXAxisLabel(L("秒")).frame(height:112)
                    }
                }
            }
        }
    }
}
