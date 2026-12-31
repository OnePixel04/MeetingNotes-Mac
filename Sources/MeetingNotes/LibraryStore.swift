import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class LibraryStore: ObservableObject {
    @Published var records:[MeetingRecord] = []
    @Published private(set) var selectedIds = Set<String>()
    var selectedId:String? { selectedIds.count == 1 ? selectedIds.first : nil }
    @Published var detail:MeetingDetail?
    @Published private(set) var loadingDetailId:String?
    @Published private(set) var detailLoadError:String?
    @Published var errorMessage:String?
    @Published var review = ReviewData()
    var reviewReadable = true
    @Published var ruleEditor:SmartRule? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var showTasks=false {willSet {if newValue {captureOrigin()}}}
    @Published var segmentEditor:SegmentRequest? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var activity = ""
    @Published var summarizing = Set<String>()
    @Published var settings = SummarySettings()
    @Published var cloud = CloudPreferences.read() {didSet {cloud.save()}}
    @Published var temporaryRoutes:[String:SummaryRoute] = [:]
    func route(_ r:MeetingRecord)->SummaryRoute {
        if let folder=r.filingFolder,cloud.policy(folder) == .local {return .local}
        if let temporary=temporaryRoutes[r.id],temporary == .local || temporary.base == cloud.base(temporary.service) {return temporary}
        return cloud.route
    }
    @Published private var choices:[String:[String:String]] = UserDefaults.standard.dictionary(forKey:"noteChoices") as? [String:[String:String]] ?? [:]
    func sceneFor(_ id:String)->NoteScene { NoteScene(rawValue:choices[id]?["scene"] ?? "") ?? settings.summaryScene }
    func depthFor(_ id:String)->SummaryMode { SummaryMode(rawValue:choices[id]?["mode"] ?? "") ?? settings.summaryMode }
    func setChoice(_ id:String,scene:NoteScene? = nil,mode:SummaryMode? = nil,reset:Bool = false) {
        guard !id.isEmpty else {return}
        if reset { choices.removeValue(forKey:id) }
        else {
            if let scene {choices[id,default:[:]]["scene"] = scene.rawValue}
            if let mode {choices[id,default:[:]]["mode"] = mode.rawValue}
        }
        UserDefaults.standard.set(choices,forKey:"noteChoices")
    }
    @Published var models:[ModelEntry] = []
    @Published var modelStatus = "准备检测本地模型服务"
    @Published var detectedServices:[LocalService] = []
    @Published var modelsCheckedAt:Date?
    private var modelRequestID = UUID()
    @Published var modelsLoading = false
    @Published var modelListError:String?
    @Published var ready = false
    @Published var query = ""
    @Published var filter = "全部记录"
    @Published var location:LibraryLocation = .all
    @Published private(set) var expandedFolders = Set<String>()
    @Published private(set) var preferredFolder:String?
    @Published var searchField:SearchField = .all
    @Published var searchEntireLibrary = false
    @Published private(set) var searching = false
    @Published private(set) var searchMatches:[SearchMatch] = []
    @Published var searchJump:SearchJump?
    @Published var storedFolders:[String] = []
    @Published var folderEditor:FolderEditorRequest? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var folderToDelete:String?
    private var deletingFolder = false
    @Published var titleEditor:MeetingRecord? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var tagEditor:MeetingRecord? {willSet {if newValue != nil {captureOrigin()}}}
    private let searchIndex = LibrarySearchIndex()
    private var searchTask:Task<Void,Never>?
    let panelAnchor=RecorderAnchor()
    var panelPoint:CGPoint?
    @Published var importPresented=false
    @Published var namesEditor:MeetingRecord? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var minutesDraft:String? {willSet {if newValue != nil {captureOrigin()}}}
    @Published var speakerToRename:SpeakerRenameTarget? {willSet {if newValue != nil {captureOrigin()}}}
    let microphone = Microphone()
    enum RecorderMode {case closed, expanded, compact}
    @Published private(set) var recorderMode:RecorderMode = .closed
    var showRecorder:Bool {recorderMode == .expanded}
    var recorderSubmitting = false
    func foldRecorder() {
        guard showRecorder, microphone.phase != .requesting, !recorderSubmitting else {return}
        recorderMode = .compact
    }
    func dismissRecorder() {
        guard !microphone.active, microphone.phase != .requesting else {return}
        microphone.close()
        recorderMode = .closed
    }
    func newRecording() {
        guard ready,!showRecorder,panel == nil,pendingImports.isEmpty,!importingBatch,NSApp.keyWindow?.attachedSheet == nil else {return}
        recorderMode = .expanded
    }
    func transcribeDraft(_ file:URL,folder:String,title:String,speakers:Int,summary:Bool,scene:NoteScene?,mode:SummaryMode) async throws {
        guard environment.transcriptionReady,!environment.isBusy,!importingBatch else {
            throw BridgeFailure(message:"转写暂不可用，请保留草稿后重试。")
        }
        let library = AppPaths.library
        guard try RecordingDrafts.list(in:library).contains(file) else {throw BridgeFailure(message:"草稿文件不存在，请检查资料库。")}
        importingBatch = true
        defer {importingBatch = false}
        if try await checkDuplicate(file) {return}
        var args:[String:Any] = ["audio_path":file.path,"project_name":folder,"origin":"app"]
        if speakers>0 {args["num_speakers"] = speakers}
        let job:JobResult = try await Engine.shared.call("transcribe_meeting_attachment",args)
        guard let id = job.archiveId else {throw BridgeFailure(message:"未获得归档编号，请检查资料库，草稿已保留。")}
        setChoice(id,scene:scene,mode:mode)
        let label = title.trimmingCharacters(in:.whitespacesAndNewlines)
        if !label.isEmpty {
            do {_ = try await Engine.shared.callRaw("metadata",["archive_id":id,"title":String(label.prefix(200))])}
            catch {errorMessage = "已提交录音，标题未保存，请稍后重命名。"}
        }
        watchJob(job.id,archiveId:id,auto:summary)
        do {try await Task.detached {try RecordingDrafts.retire(file,archiveID:id,library:library)}.value}
        catch {errorMessage = "录音已提交，草稿仍保留。"+error.localizedDescription}
        query = "";openLocation(.all);await refresh();select(id)
    }
    @Published var pendingImports:[URL] = []
    @Published var deletionCandidate:DeletionRequest?
    @Published var managingRecords = Set<String>()
    let broker = NativeBroker()
    let environment = EnvironmentManager()
    private var scopedURL:URL?
    private var timer:Timer?
    private var refreshing = false
    @Published private var importingBatch=false
    var maintenanceBlocked:Bool {
        recorderMode != .closed || importingBatch || panel != nil ||
        !managingRecords.isEmpty || !summarizing.isEmpty || records.contains(where: { $0.isBusy })
    }
    private var selectionInitialized = false
    var menuTracking = false
    private var watchedJobs = Set<String>()
    private var summarizingTasks:[String:Task<Void,Never>] = [:]
    private var detailCache = DetailCache()
    private var detailReads:[String:(revision:DetailRevision,token:UUID,task:Task<MeetingDetail,Error>)] = [:]
    private let detailReader:(String) async throws -> MeetingDetail
    init(detailReader:@escaping (String) async throws -> MeetingDetail = { id in
        try await Engine.shared.call("detail",["archive_id":id])
    }) { self.detailReader = detailReader }
    var searchText:String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    var folders:[String] {
        Set(storedFolders + records.compactMap(\.filingFolder) + ["未分类"]).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    var sources:[String] { Set(records.map(\.sourceLabel)).sorted() }
    var tags:[String] { Set(records.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    var suggestedTags:[String] {
        let common = ["项目进展","需求讨论","方案评审","工作安排","客户沟通","问题排查","技术交流","培训学习","复盘总结","商务洽谈","家庭生活"]
        return common + tags.filter { !common.contains($0) }
    }
    var scopedRecords:[MeetingRecord] { records(in:location) }
    func records(in scope:LibraryLocation)->[MeetingRecord] {
        records.filter { record in
            switch scope {
            case .smart(let id): return review.rules.first{$0.id==id}?.matches(record,marked:marked(record.id)) ?? false
            case .archive: return record.isArchived
            case .folder(let folder): return !record.isArchived && record.filingFolder == folder
            case .source(let source): return !record.isArchived && record.sourceLabel == source
            case .tag(let tag): return !record.isArchived && record.tags.contains(tag)
            case .all:
                guard !record.isArchived else { return false }
                switch filter {
                case "处理中": return record.isBusy
                case "待纪要": return record.hasTranscript && !record.hasSummary
                case "技能记录": return record.origin != "app"
                default: return true
                }
            }
        }
    }
    var visibleRecords:[MeetingRecord] {
        if searchText.isEmpty { return scopedRecords }
        if searching { return [] }
        return searchMatches.map(\.record)
    }
    func toggleFolder(_ name:String) {
        if expandedFolders.remove(name) != nil {
            if preferredFolder == name { preferredFolder = nil }
            if location == .folder(name) { location = .all }
        } else {
            expandedFolders.insert(name)
            preferredFolder = name
            if !isBrowsingRecordings { location = .all }
        }
    }
    var isBrowsingRecordings:Bool {
        switch location {
        case .all,.folder: return true
        default: return false
        }
    }
    var searchScope:LibraryLocation {
        if isBrowsingRecordings,let preferredFolder { return .folder(preferredFolder) }
        return location
    }
    func openLocation(_ destination:LibraryLocation) {
        if case .folder(let folder) = destination {
            expandedFolders.insert(folder);preferredFolder = folder
        } else { preferredFolder = nil }
        location = destination
        filter = "全部记录"
    }
    func updateSearch() {
        searchTask?.cancel()
        let query = searchText
        if let jump = searchJump,jump.query != query { searchJump = nil }
        guard !query.isEmpty else {
            searchMatches = [];searching = false;searchJump = nil
            reconcileSelection()
            return
        }
        searching = true
        let candidates = searchEntireLibrary ? records : records(in:searchScope)
        let field = searchField
        let library = NativeLibrary()
        searchTask = Task {
            do {
                try await Task.sleep(for:.milliseconds(180))
                let matches = try await searchIndex.search(candidates,query:query,field:field,library:library)
                try Task.checkCancellation()
                searchMatches = matches;searching = false
                reconcileSelection()
            } catch { /* Superseded by the next query. */ }
        }
    }
    func showHit(_ hit:SearchHit,record:MeetingRecord) {
        select(record.id)
        searchJump = SearchJump(recordId:record.id,hit:hit,query:searchText)
    }
    func recordingsFiled(in folder:String)->[MeetingRecord] {
        records.filter { $0.filingFolder == folder }
    }
    func requestFolderDeletion(_ folder:String) {
        guard folder != "未分类",!deletingFolder else { return }
        let filed = recordingsFiled(in:folder)
        if filed.isEmpty {
            folderToDelete = folder
        } else {
            errorMessage = "「\(folder)」还有 \(filed.count) 条录音，其中 \(filed.filter(\.isArchived).count) 条已归档。请先通过文件夹的右键菜单移动录音。"
        }
    }
    func deleteFolder(_ folder:String) {
        guard !deletingFolder else { return }
        deletingFolder = true
        Task {
            defer { deletingFolder = false }
            do {
                let _:FolderResult = try await Engine.shared.call("delete_empty_folder",["name":folder])
                storedFolders.removeAll { $0 == folder }
                expandedFolders.remove(folder)
                if preferredFolder == folder { preferredFolder = nil }
                if location == .folder(folder) { location = .all }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
    func saveFolder(_ name:String,records targets:[MeetingRecord]) async throws {
        let ids = Set(targets.map(\.id))
        guard targets.allSatisfy(canManage) else { throw BridgeFailure(message:"请等所选录音处理完成") }
        managingRecords.formUnion(ids)
        defer { managingRecords.subtract(ids) }
        let folder:FolderResult = try await Engine.shared.call("new_folder",["name":name])
        if !storedFolders.contains(folder.name) { storedFolders.append(folder.name) }
        if !ids.isEmpty {
            let result:MoveResult = try await Engine.shared.call("move_records",["archive_ids":Array(ids),"category":folder.name])
            managingRecords.subtract(ids)
            await refresh()
            if !result.failed.isEmpty {
                throw BridgeFailure(message:"已移动 \(result.movedIds.count) 条。其余录音："+result.failed.map(\.error).joined(separator:"；"))
            }
        } else {
            openLocation(.folder(folder.name))
        }
    }
    func moveRecords(_ ids:[String],toFolder folder:String) {
        let targets = records.filter { ids.contains($0.id) && $0.filingFolder != folder }
        guard !targets.isEmpty,targets.allSatisfy(canManage) else { return }
        Task {
            do {
                try await saveFolder(folder,records:targets)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
    func saveTags(_ tags:[String],record:MeetingRecord) async throws {
        _ = try await Engine.shared.callRaw("edit_tags",["archive_id":record.id,"tags":tags])
        await refresh()
    }
    var archiveCount:Int { records.filter(\.isArchived).count }
    var activeCount:Int { records.count-archiveCount }
    var selectedRecords:[MeetingRecord] { visibleRecords.filter { selectedIds.contains($0.id) } }
    func reconcileSelection(chooseFirst:Bool = true) {
        setSelection(RecordSelection.reconcile(selectedIds,visible:visibleRecords.map(\.id),chooseFirst:chooseFirst))
    }
    func selectAllVisible() { setSelection(Set(visibleRecords.map(\.id))) }
    func contextRecords(_ ids:Set<String>)->[MeetingRecord] { visibleRecords.filter { ids.contains($0.id) } }
    func contextRecords(for record:MeetingRecord)->[MeetingRecord] {
        contextRecords(RecordSelection.contextTargets(clicked:record.id,selected:selectedIds))
    }
    func canManage(_ record:MeetingRecord)->Bool {
        !record.isBusy && !summarizing.contains(record.id) && !managingRecords.contains(record.id)
    }
    func bootstrap() {
        if let data = UserDefaults.standard.data(forKey:"libraryBookmark") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData:data,options:[.withSecurityScope],relativeTo:nil,bookmarkDataIsStale:&stale) {
                _ = url.startAccessingSecurityScopedResource(); scopedURL = url
            }
        }
        guard scopedURL != nil else { ready = false; return }
        do {
            _ = try FileManager.default.contentsOfDirectory(at:AppPaths.library,includingPropertiesForKeys:nil)
            try RuntimeAssets.prepare()
            ready = true; broker.accessReady = true;broker.start(); loadSettings(); startRefreshing();environment.check()
        } catch { ready = false }
    }
    func grantLibraryAccess() {
        guard recorderMode == .closed, microphone.phase == .idle else {errorMessage="请先结束录音并关闭草稿，再切换资料库。";return}
        guard !importingBatch,managingRecords.isEmpty,!environment.isBusy,records.allSatisfy({!$0.isBusy}),summarizing.isEmpty else {errorMessage = "请完成正在处理的任务后再切换资料库";return}
        let panel = NSOpenPanel(); panel.title = "选择会议资料库文件夹"; panel.prompt = "使用此资料库"
        panel.message = "App 与技能将在这个文件夹中共同保存原始录音、逐字稿和会议纪要。"
        panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.directoryURL = AppPaths.library
        if panel.runModal() == .OK, let url = panel.url {
            if let data = try? url.bookmarkData(options:[.withSecurityScope],includingResourceValuesForKeys:nil,relativeTo:nil) {
                UserDefaults.standard.set(data,forKey:"libraryBookmark")
            }
            _ = url.startAccessingSecurityScopedResource(); scopedURL = url
            UserDefaults.standard.set(url.path,forKey:"libraryPath")
            searchTask?.cancel();searchMatches = [];query = "";location = .all;preferredFolder = nil;expandedFolders = [];storedFolders = []
            records = [];selectedIds = [];detail = nil;detailCache = DetailCache();selectionInitialized = false
            do {try RuntimeAssets.prepare()} catch {errorMessage = error.localizedDescription;return}
            ready = true; broker.accessReady = true;broker.start(); loadSettings(); startRefreshing();environment.check()
        }
    }
    private func startRefreshing() {
        loadReview()
        Task {
            let tagMigration = AppPaths.state.appendingPathComponent("tags-v1.json")
            if !FileManager.default.fileExists(atPath:tagMigration.path),
               FileManager.default.isExecutableFile(atPath:AppPaths.runtime.appendingPathComponent(".venv/bin/python").path) {
                do { _ = try await Engine.shared.callRaw("backfill_tags") }
                catch { errorMessage = error.localizedDescription }
            }
            let moves = AppPaths.state.appendingPathComponent("folder-moves")
            if let files = try? FileManager.default.contentsOfDirectory(atPath:moves.path),files.contains(where:{$0.hasSuffix(".json")}) {
                do { _ = try await Engine.shared.callRaw("recover_moves") }
                catch { errorMessage = error.localizedDescription }
            }
            await refresh()
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in Task { @MainActor in await self?.refresh() } }
        }
    }
    func refresh() async {
        guard ready,!refreshing,!menuTracking,managingRecords.isEmpty else { return }; refreshing = true; defer { refreshing = false }
        do {
            let result:LibraryPayload = try await Engine.shared.call("library")
            guard managingRecords.isEmpty,!menuTracking else { return }
            let changed = records != result.records
            if changed { records = result.records;await syncTasks() }
            if let folders = result.folders,storedFolders != folders { storedFolders = folders }
            if changed && !searchText.isEmpty { updateSearch() }
            detailCache.retain(Set(records.map(\.id)))
            if !selectionInitialized {
                selectionInitialized = true
                if let flag = CommandLine.arguments.firstIndex(of:"--select"),CommandLine.arguments.count > flag+1,
                    visibleRecords.contains(where:{$0.id == CommandLine.arguments[flag+1]}) { select(CommandLine.arguments[flag+1]) }
                else { select(visibleRecords.first?.id) }
            }
            if searching { return }
            reconcileSelection(chooseFirst:false)
            if let id = selectedId { try await loadDetail(id) }
            else if detail != nil { detail = nil;loadingDetailId = nil }
            for record in records where !importingBatch && record.isBusy && record.origin == "app" && record.jobId != nil && !watchedJobs.contains(record.jobId!) {
                watchJob(record.jobId!,archiveId:record.id)
            }
        } catch { if records.isEmpty { errorMessage = error.localizedDescription } }
    }
    func select(_ id:String?) {
        setSelection(id.map { Set([$0]) } ?? [])
    }
    func setSelection(_ ids:Set<String>) {
        let valid = ids.intersection(Set(visibleRecords.map(\.id)))
        guard valid != selectedIds else { return }
        selectedIds = valid
        detailLoadError = nil
        guard let id = selectedId,let record = records.first(where:{$0.id == id}) else { detail = nil;loadingDetailId = nil;return }
        if let cached = detailCache.value(for:DetailRevision(record)) {
            detail = cached;loadingDetailId = nil
        } else {
            detail = nil;loadingDetailId = id
            requestSelectedDetail(id)
        }
    }
    func loadDetail(_ id:String) async throws {
        guard let record = records.first(where:{$0.id == id}) else { return }
        let revision = DetailRevision(record)
        if let cached = detailCache.value(for:revision) {
            if selectedId == id,!menuTracking {
                if detail != cached { detail = cached }
                loadingDetailId = nil;detailLoadError = nil
            }
            return
        }
        let task:Task<MeetingDetail,Error>
        let token:UUID
        if let pending = detailReads[id],pending.revision == revision { task = pending.task;token = pending.token }
        else {
            let read = detailReader
            token = UUID();task = Task { try await read(id) };detailReads[id] = (revision,token,task)
        }
        do {
            let result = try await task.value
            if detailReads[id]?.token == token { detailReads.removeValue(forKey:id) }
            // A response read before a metadata/file change must not be cached as current.
            if let current = records.first(where:{$0.id == id}),DetailRevision(current) == revision {
                detailCache.insert(result,revision:revision)
                if selectedId == id,!menuTracking {
                    if detail != result { detail = result }
                    loadingDetailId = nil;detailLoadError = nil
                }
            } else if selectedId == id {
                requestSelectedDetail(id)
            }
        } catch {
            if detailReads[id]?.token == token { detailReads.removeValue(forKey:id) }
            if selectedId == id,detail == nil,records.first(where:{$0.id == id}).map({DetailRevision($0)}) == revision {
                loadingDetailId = nil;detailLoadError = error.localizedDescription
            }
            throw error
        }
    }
    private func requestSelectedDetail(_ id:String) {
        Task { try? await loadDetail(id) }
    }
    func retryDetail() {
        guard let id = selectedId else { return }
        detailLoadError = nil;loadingDetailId = id;detailCache.remove(id);requestSelectedDetail(id)
    }
    func chooseAudio() {
        guard !showRecorder, panel == nil else {return}
        importPresented=true
    }

    @discardableResult func addImports(_ urls:[URL])->Bool {
        guard !showRecorder, panel == nil || panel == .importing else {return false}
        let media=urls.filter { url in
            guard url.isFileURL, let type=UTType(filenameExtension:url.pathExtension) else {return false}
            return type.conforms(to:.audio) || type.conforms(to:.movie)
        }
        guard !media.isEmpty else {return false}
        if !importPresented {importPresented=true}
        for url in media where !pendingImports.contains(url) {pendingImports.append(url)}
        return true
    }

    func pickAudio() {
        guard importPresented, let window=NSApp.keyWindow,window.attachedSheet == nil else {return}
        let picker=NSOpenPanel()
        picker.title="选择录音或视频"
        picker.prompt="添加"
        picker.allowsMultipleSelection=true
        picker.allowedContentTypes=[.audio,.movie]
        picker.beginSheetModal(for:window) { [weak self] response in
            guard let self,response == .OK,self.importPresented else {return}
            self.addImports(picker.urls)
        }
    }
    func importFiles(_ urls:[URL], project:String = "未分类", speakers:Int? = nil,scene:NoteScene? = nil,mode:SummaryMode? = nil) {
        guard environment.transcriptionReady,!environment.isBusy else {errorMessage = "请先在设置的「转写环境」中检查并配置环境";return}
        guard !importingBatch else {errorMessage="请等当前批次完成导入。";return}
        importingBatch=true
        Task {
            defer {importingBatch=false}
            for url in urls {
                activity = "正在归档 \(url.lastPathComponent)"
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    if try await checkDuplicate(url) {continue}
                    var args:[String:Any] = ["audio_path":url.path,"project_name":project,"origin":"app"]
                    if let speakers { args["num_speakers"] = speakers }
                    let job:JobResult = try await Engine.shared.call("transcribe_meeting_attachment",args)
                    if let id = job.archiveId { setChoice(id,scene:scene,mode:mode) }
                    watchJob(job.id,archiveId:job.archiveId ?? "")
                    openLocation(.all);query = "";await refresh();select(job.archiveId)
                } catch { errorMessage = error.localizedDescription }
            }
            activity = ""
        }
    }
    private func watchJob(_ id:String,archiveId:String,auto:Bool? = nil) {
        let shouldSummarize = auto ?? settings.autoSummarize
        let initialCloud = cloud
        guard !watchedJobs.contains(id) else { return }; watchedJobs.insert(id)
        Task {
            defer { watchedJobs.remove(id) }
            for _ in 0..<7200 {
                try? await Task.sleep(for:.seconds(2))
                do {
                    let job:JobResult = try await Engine.shared.call("get_transcription_status",["job_id":id])
                    if job.status == "completed" {
                        await refresh()
                        if shouldSummarize { generateSummary(archiveId,automatic:initialCloud) }
                        return
                    }
                    if job.status == "failed" { await refresh(); return }
                } catch { errorMessage = error.localizedDescription; return }
            }
        }
    }
    func generateSummary(_ id:String? = nil,automatic:CloudPreferences? = nil) {
        guard let id = id ?? selectedId,!summarizing.contains(id) else { return }
        guard let record = records.first(where:{$0.id == id}),!record.isArchived,!managingRecords.contains(id) else { return }
        let requestedMode = depthFor(id)
        let requestedScene = sceneFor(id)
        let selectedRoute = route(record)
        let preferences=cloud
        let folder=record.filingFolder ?? ""
        let model=selectedRoute.model
        summarizing.insert(id)
        summarizingTasks[id] = Task {
            defer { summarizing.remove(id); summarizingTasks[id] = nil }
            do {
                let current:MeetingDetail = try await Engine.shared.call("detail",["archive_id":id])
                guard current.record.jobId == record.jobId else {throw BridgeFailure(message:"转写任务已变化，请刷新后重试。")}
                var partialJob = ""
                if let transcript=current.transcript, transcript.truncated {
                    guard automatic == nil else {throw BridgeFailure(message:"「"+record.title+"」仍有片段未恢复。请回听核对，或手动选择生成部分纪要。")}
                    let alert=NSAlert()
                    alert.messageText="逐字稿不完整，要生成部分纪要吗？"
                    let ranges=transcript.warnings.filter{$0.hasPrefix("待补录或核对")}.prefix(4)
                    alert.informativeText=([record.title,"将排除异常时段和重叠发言，在纪要中标明缺失范围。"] + Array(ranges)).joined(separator:"\n")
                    alert.addButton(withTitle:"取消")
                    alert.addButton(withTitle:"仅总结有效部分")
                    guard alert.runModal() == .alertSecondButtonReturn else {return}
                    partialJob=record.jobId ?? ""
                }
                if selectedRoute != .local {
                    try selectedRoute.validate()
                    let key=try CloudKey(route:selectedRoute).read()
                    let ds=selectedRoute.service == .deepseek
                    if !ds || selectedRoute != preferences.route || preferences.confirm || folder.isEmpty || preferences.policy(folder) != .allow || (automatic != nil && automatic != preferences) {
                        let alert=NSAlert()
                        alert.messageText="将「"+record.title+"」的文字发送给 "+selectedRoute.service.label+"？"
                        let mask=preferences.mask ? "已开启规则脱敏，仍可能包含敏感内容。" : "未脱敏，将包含原文和发言人名称。"
                        let fee=ds ? String(format:"估算预算 ¥%.2f",Double(preferences.cents)/100) : "以服务商账单为准，不适用 DeepSeek 预算。"
                        alert.informativeText=[record.folderName+" · "+model+" · "+requestedMode.label,selectedRoute.base,mask,"发送逐字稿、时间标记和复核草稿，不上传音频。",fee].joined(separator:"\n")
                        alert.addButton(withTitle:"取消")
                        alert.addButton(withTitle:"同意并生成")
                        guard alert.runModal() == .alertSecondButtonReturn else {return}
                    }
                    guard preferences == cloud,route(record) == selectedRoute else {throw BridgeFailure(message:"授权设置已变更，请重新生成。")}
                    let args:[String:Any]=["partial_job":partialJob,"provider":selectedRoute.service.rawValue,"cloud_base":selectedRoute.base,"cloud_key":key,"model":model,"approved_id":id,"approved_folder":folder,"approved_job":record.jobId ?? "","summary_mode":requestedMode.rawValue,"summary_scene":requestedScene.rawValue,"mask":preferences.mask,"budget_cents":preferences.cents]
                    let result:MeetingDetail = try await Engine.shared.call("summarize",["archive_id":id,"settings":args])
                    if selectedId == id {detail=result}
                    await refresh()
                    return
                }
                await connectModels()
                var chosen = settings
                chosen.summaryMode = requestedMode
                chosen.summaryScene = requestedScene
                if let model = LocalModelService.choose(models,previous:settings.model,preferLoaded:settings.autoSelectLoaded) {
                    chosen.model = model.instanceIdentifier ?? model.id
                    if model.isLoaded {
                        chosen.autoPrepareModel = false
                        if let capacity = model.serverContext,capacity > 0 {
                            chosen.contextLength = min(chosen.contextLength,capacity)
                        }
                    }
                    settings.model = model.id;saveSettings()
                } else if settings.model.isEmpty || settings.autoSelectLoaded && !models.isEmpty {throw BridgeFailure(message:"请在 AI 纪要设置中选择模型，或手动填写所用服务的模型标识")}
                if settings.service != .lmStudio {chosen.autoPrepareModel = false}
                let result:MeetingDetail = try await Engine.shared.call("summarize",["archive_id":id,"settings":chosen.dictionary.merging(["partial_job":partialJob]) {_,new in new}])
                if selectedId == id { detail = result }
                await refresh()
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func retryTranscription(_ id:String) {
        Task {
            do {
                let job:JobResult = try await Engine.shared.call("retry",["archive_id":id])
                watchJob(job.id,archiveId:id); await refresh()
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func selectModelProvider(_ provider:LocalProvider) {
        guard provider != settings.provider else {return}
        modelRequestID = UUID();settings.selectProvider(provider)
        models = [];detectedServices = [];modelListError = nil;modelStatus = "准备检测 "+provider.label
        saveSettings()
    }
    func useDetectedService(_ service:LocalService) {
        selectModelProvider(service.provider);settings.endpoint = service.endpoint;saveSettings()
    }
    func connectModels() async {
        let id = UUID();modelRequestID = id
        let snapshot = settings
        modelsLoading = true; modelStatus = "正在检测本地模型服务…"; modelListError = nil
        defer {if modelRequestID == id {modelsLoading = false}}
        do {
            let result = try await LocalModelService.discover(snapshot)
            guard modelRequestID == id,settings.provider == snapshot.provider,settings.endpoint == snapshot.endpoint,settings.apiKey == snapshot.apiKey else {return}
            detectedServices = result.services;modelStatus = result.message;modelsCheckedAt = Date()
            if let selected = result.selected {
                settings.adopt(selected.provider,endpoint:selected.endpoint);models = selected.models
                if let choice = LocalModelService.choose(models,previous:settings.model,preferLoaded:settings.autoSelectLoaded) {settings.model = choice.id}
                saveSettings()
            } else {models = []}
        } catch is CancellationError {}
        catch {if modelRequestID == id {modelStatus = "服务检测未完成";modelListError = error.localizedDescription}}
    }
    func openModelManager() async {
        do {try await LocalModelService.openManager(settings);await connectModels()}
        catch {modelListError = error.localizedDescription}
    }
    func saveSettings() {
        do {
            let dir = AppPaths.library.appendingPathComponent("设置",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent("app.json")
            try JSONEncoder().encode(settings).write(to:url,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        } catch { errorMessage = error.localizedDescription }
    }
    private func loadSettings() {
        temporaryRoutes.removeAll()
        cloud = CloudPreferences.read()
        let url = AppPaths.library.appendingPathComponent("设置/app.json")
        if let data = try? Data(contentsOf:url),let settings = try? JSONDecoder().decode(SummarySettings.self,from:data) { self.settings = settings }
    }
    func saveMinutes(_ text:String) async {
        guard let job = detail?.record.jobId else { return }
        do {
            _ = try await Engine.shared.callRaw("archive_meeting_minutes",["job_id":job,"minutes_markdown":text,"source":"app-edited"])
            await refresh()
        } catch { errorMessage = error.localizedDescription }
    }
    func renameRecording(_ original:MeetingRecord, to title:String) async throws {
        let id = original.id
        guard let current = records.first(where: { $0.id == id }), current.title == original.title else {
            throw BridgeFailure(message:"录音已发生变化，请取消后重新打开。")
        }
        guard canManage(current) else { throw BridgeFailure(message:"请等录音处理完成后再试。") }
        managingRecords.insert(id)
        defer { managingRecords.remove(id) }
        let result:MeetingDetail = try await Engine.shared.call("metadata",["archive_id":id,"title":title])
        guard result.record.id == id, result.record.title == title else {
            throw BridgeFailure(message:"名称未保存，请重试。")
        }
        detailCache.remove(id)
        if let index = records.firstIndex(where: { $0.id == id }) { records[index].title = title }
        if selectedId == id { detail = result }
        if !searchText.isEmpty { updateSearch() }
    }
    func renameSpeakers(_ names:[String:String],title:String) async {
        guard let id = selectedId else { return }
        do {
            let result:MeetingDetail = try await Engine.shared.call("metadata",["archive_id":id,"speaker_names":names,"title":title])
            detail = result; await refresh()
        } catch { errorMessage = error.localizedDescription }
    }
    func renameSpeaker(archiveId:String,key:String,name:String) async throws {
        let result:MeetingDetail = try await Engine.shared.call("metadata",["archive_id":archiveId,"speaker_key":key,"speaker_name":name])
        if selectedId == archiveId { detail = result }
        await refresh()
    }
    func setArchived(_ record:MeetingRecord,archived:Bool) {
        setArchived([record],archived:archived)
    }
    func setArchived(_ targets:[MeetingRecord],archived:Bool) {
        guard !targets.isEmpty,targets.allSatisfy(canManage) else { return }
        let ids = Set(targets.map(\.id));managingRecords.formUnion(ids)
        Task {
            do {
                _ = try await Engine.shared.callRaw("set_archived_batch",["archive_ids":targets.map(\.id),"archived":archived])
                for index in records.indices where ids.contains(records[index].id) {
                    records[index].archivedAt = archived ? ISO8601DateFormatter().string(from:Date()) : nil
                }
                managingRecords.subtract(ids)
                reconcileSelection();await refresh()
            } catch { managingRecords.subtract(ids);errorMessage = error.localizedDescription }
        }
    }
    func permanentlyDelete(_ targets:[MeetingRecord]) async throws -> BatchDeletionResult {
        guard !targets.isEmpty,targets.allSatisfy({$0.isArchived && canManage($0)}) else { throw BridgeFailure(message:"请先完成处理，并将所选录音移入已归档") }
        let ids = Set(targets.map(\.id));managingRecords.formUnion(ids)
        if let selectedId,ids.contains(selectedId) { detail = nil }
        do {
            let result:BatchDeletionResult = try await Engine.shared.call("delete_archived_batch",["archive_ids":targets.map(\.id),"confirm_archive_ids":targets.map(\.id)])
            for id in result.deletedIds {
                setChoice(id,reset:true)
                UserDefaults.standard.removeObject(forKey:"resume."+id)
            }
            changeReview {data in
                data.tasks.removeAll{result.deletedIds.contains($0.recordID)}
                for id in result.deletedIds {data.marks[id]=nil;data.synced[id]=nil}
            }
            records.removeAll(where:{result.deletedIds.contains($0.id)})
            managingRecords.subtract(ids);reconcileSelection();await refresh()
            return result
        } catch {
            managingRecords.subtract(ids)
            if let selectedId { try? await loadDetail(selectedId) }
            throw error
        }
    }
    func revealArchive() { if let path = detail?.record.archiveDir { NSWorkspace.shared.open(URL(fileURLWithPath:path)) } }
    func exportFile(_ kind:String) {
        guard let d = detail else { return }
        let source:URL
        if kind == "纪要" {
            guard let path = d.record.minutesPath else { return }; source = URL(fileURLWithPath:path)
        } else {
            guard let job = d.record.jobId,let data = try? Data(contentsOf:NativeLibrary().jobDirectory().appendingPathComponent("\(job).json")),
                  let obj = try? JSONSerialization.jsonObject(with:data) as? [String:Any],let output = obj["output_dir"] as? String else { return }
            source = URL(fileURLWithPath:output).appendingPathComponent("transcript.\(kind)")
        }
        let panel = NSSavePanel(); panel.nameFieldStringValue = d.record.title + (kind == "纪要" ? "-会议纪要.md" : ".\(kind)")
        if panel.runModal() == .OK,let target = panel.url {
            do {
                let data = try Data(contentsOf:source);try data.write(to:target,options:.atomic)
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
