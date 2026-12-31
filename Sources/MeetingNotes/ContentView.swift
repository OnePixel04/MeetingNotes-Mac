import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct ContentView:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.openSettings) private var openSettings
    @State private var recordAnchor = RecorderAnchor()
    @State private var isDropping = false
    @State private var columnVisibility:NavigationSplitViewVisibility = .all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        workspace
        .confirmationDialog("删除空文件夹？",isPresented:Binding(
            get:{store.folderToDelete != nil},set:{if !$0 { store.folderToDelete = nil }}
        ),titleVisibility:.visible,presenting:store.folderToDelete) { folder in
            Button("删除文件夹",role:.destructive) { store.deleteFolder(folder) }
            Button("取消",role:.cancel) {}
        } message: { folder in
            Text("将移除「\(folder)」。")
        }
    }
    private var workspace:some View {
        Group {
            if store.ready {
                NavigationSplitView(columnVisibility:$columnVisibility) {
                    LibrarySidebar()
                        .accessibilityHidden(store.showRecorder)
                        .navigationSplitViewColumnWidth(
                            min:DesignTokens.ColumnWidth.sidebarMin,
                            ideal:DesignTokens.ColumnWidth.sidebarIdeal,
                            max:DesignTokens.ColumnWidth.sidebarMax
                        )
                } content: {
                    RecordingListColumn()
                        .accessibilityHidden(store.showRecorder)
                        .navigationSplitViewColumnWidth(
                            min:DesignTokens.ColumnWidth.listMin,
                            ideal:DesignTokens.ColumnWidth.listIdeal,
                            max:DesignTokens.ColumnWidth.listMax
                        )
                } detail: {
                    detailPane
                        .accessibilityHidden(store.showRecorder)
                }
                .navigationSplitViewStyle(.balanced)
            } else { WelcomeView() }
        }
        .tint(.indigo)
        .toolbar {
            ToolbarItemGroup(placement:.primaryAction) {
                Button {if store.showRecorder {store.foldRecorder()} else {store.newRecording()}} label:{
                    Label("新建录音",systemImage:"record.circle").foregroundStyle(.red)
                }.background(RecorderMarker(anchor:recordAnchor,toolbar:true)).help("新建录音 ⌘N").disabled(!store.ready || store.panel != nil)
                Button(action:store.chooseAudio) { Label("导入录音",systemImage:"plus") }.help("导入录音 ⌘O").disabled(!store.ready || store.showRecorder || store.panel != nil)
                Button { if store.panel == nil && !store.showRecorder {openSettings()} } label: { Label("设置",systemImage:"slider.horizontal.3") }.help("模型与偏好设置").disabled(store.showRecorder || store.panel != nil)
            }
        }
        .overlay {
            if isDropping && !store.showRecorder && store.panel == nil {
                Color.clear.glassEffect(.regular,in:RoundedRectangle(cornerRadius:24)).overlay {
                    VStack(spacing:16) { Image(systemName:"waveform.badge.plus").font(.system(size:52)).foregroundStyle(.indigo);Text("松开以导入录音").font(.title2.weight(.semibold)) }
                }.padding(28).allowsHitTesting(false)
                    .transition(.scale(scale:0.975).combined(with:.opacity))
            }
        }
        .motion(AppMotion.reveal,when:isDropping)
        .dropDestination(for:URL.self) { urls,_ in
            guard store.ready,store.panel == nil,store.addImports(urls) else {return false}
            return true
        } isTargeted: {isDropping=$0}
        .overlay {
            RecorderLayer(mic:store.microphone,anchor:recordAnchor)
                .background(RecorderMarker(anchor:recordAnchor,toolbar:false))
                .disabled(store.panel != nil)
        }
        // The panel's full-size shield intercepts clicks. Disabling hit testing on
        // NavigationSplitView drops the toolbar inset in a SwiftUI Window on macOS 27.
        .accessibilityHidden(store.panel != nil)
        .overlay { LibraryPanelLayer() }
        .sheet(isPresented:Binding(
            get:{store.importPresented},
            set:{if !$0 {store.closePanel(.importing)}}
        )) {
            ImportOptionsView()
                .environmentObject(store)
                .environment(\.closeLibraryPanel,PanelDismiss(store:store,panel:.importing))
        }
        .sheet(item:$store.deletionCandidate) { PermanentDeleteSheet(request:$0).environmentObject(store) }
        .alert("暂时无法完成操作",isPresented:Binding(get:{store.errorMessage != nil},set:{if !$0 { store.errorMessage = nil }})) {
            Button("好",role:.cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("openSettings"))) { _ in if store.panel == nil && !store.showRecorder {openSettings()} }
        .onReceive(NotificationCenter.default.publisher(for:.libraryChanged)) { _ in Task { await store.refresh() } }
        .onChange(of:store.filter) { _,_ in store.updateSearch() }
        .onChange(of:store.location) { _,_ in store.updateSearch() }
        .onChange(of:store.query) { _,_ in store.updateSearch() }
        .onChange(of:store.review.marks.keys.sorted()) { _,_ in
            if case .smart = store.location {store.updateSearch()}
        }
        .onChange(of:store.searchField) { _,_ in store.updateSearch() }
        .onChange(of:store.searchEntireLibrary) { _,_ in store.updateSearch() }
    }

    @ViewBuilder private var detailPane:some View {
        Group {
            if store.selectedRecords.count > 1 {
                MultipleSelectionView(records:store.selectedRecords)
            } else if let detail = store.detail,detail.record.id == store.selectedId {
                MeetingDetailView(detail:detail)
                    .transition(.opacity)
            } else if let record = store.selectedRecords.first {
                DetailLoadingView(record:record,error:store.detailLoadError,retry:store.retryDetail)
                    .transition(.opacity)
            } else if store.searching {
                ProgressView("正在搜索").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if !store.visibleRecords.isEmpty {
                ContentUnavailableView("选择录音",systemImage:"cursorarrow.click",description:Text("单击查看内容，按住 Shift 连选，或按住 ⌘ 点选多条。"))
            } else if !store.query.isEmpty || (store.filter != "全部记录" && store.filter != "已归档") {
                ContentUnavailableView {
                    Label("没有匹配的录音",systemImage:"magnifyingglass")
                } description: {
                    Text("试试其他关键词，或在搜索范围中选择整个资料库。")
                } actions: {
                    Button("清除搜索与筛选") {
                        store.query = ""
                        store.openLocation(.all)
                    }
                }
            } else if store.location == .archive {
                ContentUnavailableView("暂无归档录音",systemImage:"archivebox",description:Text("在录音上右键选择「归档录音」。归档后可在这里恢复或彻底删除。"))
            } else if case .folder(let name) = store.location {
                ContentUnavailableView {
                    Label(name,systemImage:"folder")
                } description: {
                    Text("此文件夹暂无录音。")
                } actions: {
                    Button("新建录音",action:store.newRecording)
                    Button("导入到此文件夹",action:store.chooseAudio)
                }
            } else if case .smart = store.location {ContentUnavailableView("没有符合规则的录音",systemImage:"folder.badge.gearshape")}
            else { EmptyLibraryView(importAction:store.chooseAudio) }
        }
        .animation(reduceMotion ? nil : AppMotion.feedback,value:store.detail?.record.id)
    }
}

struct LibrarySidebar:View {
    @EnvironmentObject var store:LibraryStore
    @State private var foldersExpanded = true
    @State private var sourceSectionExpanded = false
    @State private var tagSectionExpanded = false
    @State private var dropTargetFolder:String?

    private var sidebarSelection:Binding<LibraryLocation?> {
        Binding {
            store.location
        } set: { next in
            guard store.panel == nil, !store.showRecorder else { return }
            guard let next,next != store.location else { return }
            store.openLocation(next)
        }
    }

    var body:some View {
        VStack(spacing:0) {
            List(selection:sidebarSelection) {
                Section {
                    SidebarNavRow(title:"全部录音",symbol:"tray.full",count:store.activeCount)
                        .tag(LibraryLocation.all)
                    SidebarNavRow(title:"已归档",symbol:"archivebox",count:store.archiveCount)
                        .tag(LibraryLocation.archive)
                }

                Section {
                    Button {store.showTasks=true} label:{
                        SidebarNavRow(title:"待办事项",symbol:"checklist",count:store.activeTasks.filter{!$0.done}.count)
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityElement(children:.ignore)
                        .accessibilityLabel("待办事项，未完成 \(store.activeTasks.filter{!$0.done}.count) 条")
                    ForEach(store.review.rules) { rule in
                        SidebarNavRow(title:rule.name,symbol:"folder.badge.gearshape",count:store.records(in:.smart(rule.id)).count)
                            .tag(LibraryLocation.smart(rule.id))
                            .contextMenu {
                                Button("编辑规则…"){store.ruleEditor=rule}
                                Button("删除智能文件夹（保留录音）",role:.destructive) {
                                    if store.location == .smart(rule.id) {store.openLocation(.all)}
                                    store.changeReview{$0.rules.removeAll{$0.id==rule.id}}
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text("智能文件夹")
                        Spacer()
                        Button {store.ruleEditor=SmartRule()} label:{Image(systemName:"plus")}.buttonStyle(.borderless).help("新建智能文件夹").accessibilityLabel("新建智能文件夹")
                    }
                }
                Section(isExpanded:$foldersExpanded) {
                    ForEach(store.folders,id:\.self) { folder in
                        let filed = store.recordingsFiled(in:folder)
                        let activeInFolder = filed.filter { !$0.isArchived }.count
                        SidebarNavRow(
                            title:folder,
                            symbol:store.location == .folder(folder) ? "folder.fill" : "folder",
                            count:activeInFolder,
                            isDropTargeted:dropTargetFolder == folder
                        )
                        .tag(LibraryLocation.folder(folder))
                        .dropDestination(for:String.self) { items,_ in
                            let ids = Array(Set(items))
                            guard !ids.isEmpty else { return false }
                            store.moveRecords(ids,toFolder:folder)
                            return true
                        } isTargeted: { targeted in
                            if targeted { dropTargetFolder = folder }
                            else if dropTargetFolder == folder { dropTargetFolder = nil }
                        }
                        .contextMenu {
                            if !filed.isEmpty {
                                Button("移动文件夹内的录音…",systemImage:"folder") {
                                    store.folderEditor = FolderEditorRequest(records:filed)
                                }.disabled(!filed.allSatisfy(store.canManage))
                            }
                            if store.storedFolders.contains(folder) {
                                Button("在访达中显示",systemImage:"folder.badge.gearshape") {
                                    NSWorkspace.shared.open(AppPaths.library.appendingPathComponent("归档/分类").appendingPathComponent(folder))
                                }
                            }
                            if folder != "未分类" {
                                Button("删除文件夹…",systemImage:"trash",role:.destructive) { store.requestFolderDeletion(folder) }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("文件夹")
                        Spacer()
                        Button { store.folderEditor = FolderEditorRequest(records:[]) } label: {
                            Image(systemName:"plus")
                        }
                        .buttonStyle(.borderless)
                        .help("新建文件夹")
                        .accessibilityLabel("新建文件夹")
                    }
                }

                if !store.sources.isEmpty {
                    Section(isExpanded:$sourceSectionExpanded) {
                        ForEach(store.sources,id:\.self) { name in
                            SidebarNavRow(title:name,symbol:sourceSymbol(for:name),count:count(.source(name)))
                                .tag(LibraryLocation.source(name))
                        }
                    } header: { Text("来源  \(store.sources.count)").monospacedDigit() }
                }

                if !store.tags.isEmpty {
                    Section(isExpanded:$tagSectionExpanded) {
                        ForEach(store.tags,id:\.self) { tag in
                            SidebarNavRow(title:tag,symbol:"tag",count:count(.tag(tag)))
                                .tag(LibraryLocation.tag(tag))
                        }
                    } header: { Text("标签  \(store.tags.count)").monospacedDigit() }
                }
            }
            // Avoid re-entering the outline delegate when adding the first recording.
            .id(store.records.isEmpty)
            .listStyle(.sidebar)
            .motion(AppMotion.reveal,when:[foldersExpanded,sourceSectionExpanded,tagSectionExpanded])

            Divider()
            VStack(alignment:.leading,spacing:6) {
                if !store.activity.isEmpty {
                    HStack(spacing:6) {
                        ProgressView().controlSize(.small)
                        Text(store.activity).lineLimit(1)
                    }.font(.caption)
                }
                HStack(spacing:7) {
                    Image(systemName:"externaldrive").font(.system(size:12)).foregroundStyle(.secondary)
                    Text("本地资料库").font(.caption)
                    Spacer()
                    Menu {
                        Button("在访达中打开资料库") { NSWorkspace.shared.open(AppPaths.library.appendingPathComponent("归档")) }
                        Button("模型与偏好设置…") { NotificationCenter.default.post(name:Notification.Name("openSettings"),object:nil) }
                        Divider()
                        Button("关于会议记录",action:AppDelegate.showAbout)
                    } label: { Image(systemName:"ellipsis.circle").frame(width:20,height:20) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("资料库选项").accessibilityLabel("资料库选项")
                }.help("录音、逐字稿和纪要保存在本机，App 与 Codex / Qoder 共享可见。")
                Text("开发人员：OnePixel04").font(.system(size:10)).foregroundStyle(.tertiary)
            }.padding(.horizontal,14).padding(.vertical,10)
        }
    }

    private func sourceSymbol(for name:String)->String {
        switch name {
        case "本机导入": return "laptopcomputer"
        case "Codex","Qoder": return "terminal"
        default: return "tray"
        }
    }

    private func count(_ location:LibraryLocation)->Int {
        store.records.lazy.filter { record in
            guard !record.isArchived else { return false }
            switch location {
            case .source(let source): return record.sourceLabel == source
            case .folder(let folder): return record.filingFolder == folder
            case .tag(let tag): return record.tags.contains(tag)
            default: return false
            }
        }.count
    }
}

private struct SidebarNavRow:View {
    @Environment(\.backgroundProminence) private var prominence
    let title:String
    let symbol:String
    let count:Int
    var isDropTargeted:Bool = false

    var body:some View {
        HStack(spacing:8) {
            Image(systemName:symbol)
                .font(.system(size:13))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width:18,alignment:.center)
            Text(title)
                .font(.system(size:13))
                .lineLimit(1)
            Spacer(minLength:4)
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(prominence == .increased ? Color(nsColor:.alternateSelectedControlTextColor) : Color.secondary)
            }
        }
        .padding(.vertical,2)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius:DesignTokens.Radius.control)
                    .stroke(Color.indigo,lineWidth:1.5)
                    .padding(.horizontal,-4)
            }
        }
        .motion(AppMotion.feedback,when:isDropTargeted)
        .motion(AppMotion.feedback,when:symbol)
        .accessibilityLabel("\(title)，\(count) 条")
    }
}

struct RecordingListColumn:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused:Bool

    private var hasStatusFilter:Bool { store.location == .all && store.filter != "全部记录" }
    private var isInsideSpecificFolder:Bool {
        if case .folder = store.location { return true }
        return false
    }
    private var listTitle:String {
        if !store.searchText.isEmpty { return "搜索结果" }
        switch store.location {
        case .smart(let id):return store.ruleName(id)
        case .all: return hasStatusFilter ? store.filter : "全部录音"
        case .archive: return "已归档"
        case .folder(let name): return name
        case .source(let name): return name
        case .tag(let name): return "# " + name
        }
    }
    private var displayedCount:Int {
        store.searchText.isEmpty ? store.visibleRecords.count : store.searchMatches.count
    }
    private var searchScopeName:String {
        switch store.searchScope {
        case .folder(let name),.source(let name),.tag(let name): return name
        case .archive: return "已归档"
        case .smart(let id):return store.ruleName(id)
        case .all: return "当前视图"
        }
    }
    private var recordSelection:Binding<Set<String>> {
        Binding {
            store.selectedIds
        } set: { ids in
            guard store.panel == nil, !store.showRecorder else { return }
            store.setSelection(ids)
        }
    }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                Text(listTitle)
                    .font(.system(size:15,weight:.semibold))
                    .lineLimit(1)
                if store.searching {
                    ProgressView().controlSize(.small)
                } else {
                    Text("\(displayedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength:4)
                if store.location == .all && store.searchText.isEmpty {
                    Menu {
                        Picker("录音状态",selection:$store.filter) {
                            Text("全部状态").tag("全部记录")
                            Text("处理中").tag("处理中")
                            Text("待纪要").tag("待纪要")
                            Text("技能记录").tag("技能记录")
                        }.pickerStyle(.inline)
                    } label: {
                        Image(systemName:hasStatusFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                            .foregroundStyle(hasStatusFilter ? Color.indigo : Color.secondary)
                            .frame(width:22,height:22)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("筛选录音状态").accessibilityLabel("筛选录音")
                }
                Menu {
                    Button("全选当前列表") { store.selectAllVisible() }
                        .disabled(store.visibleRecords.isEmpty)
                    Button("取消选择") { store.select(nil) }
                        .disabled(store.selectedIds.isEmpty)
                } label: {
                    Image(systemName:"ellipsis").foregroundStyle(.secondary).frame(width:22,height:22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("列表选项 · Shift 连选 · ⌘ 点选 · ⌘A 全选").accessibilityLabel("列表选项")
            }
            .padding(.horizontal,14).padding(.top,12).padding(.bottom,8)

            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").font(.system(size:12)).foregroundStyle(.secondary)
                TextField("搜索标题、逐字稿与纪要",text:$store.query)
                    .help("多个关键词用空格分隔")
                    .disabled(store.panel != nil || store.showRecorder)
                    .focused($searchFocused)
                    .onSubmit {
                        if !store.searching,let match = store.searchMatches.first,let hit = match.hits.first {
                            store.showHit(hit,record:match.record)
                        }
                    }
                    .textFieldStyle(.plain).font(.system(size:12))
                    .accessibilityLabel("搜索录音")
                if !store.query.isEmpty {
                    Button { store.query = "" } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal,9).padding(.vertical,6)
            .glassEffect(.regular,in:Capsule())
            .padding(.horizontal,12).padding(.bottom,8)

            if !store.searchText.isEmpty {
                HStack(spacing:8) {
                    Picker("搜索范围",selection:$store.searchEntireLibrary) {
                        Text(searchScopeName).tag(false)
                        Text("整个资料库").tag(true)
                    }
                    Picker("搜索内容",selection:$store.searchField) {
                        ForEach(SearchField.allCases) { field in Text(field.rawValue).tag(field) }
                    }
                }
                .labelsHidden().controlSize(.small)
                .padding(.horizontal,12).padding(.bottom,8)
            }

            Divider()

            Group {
                if store.searching {
                    ProgressView("正在搜索")
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if displayedCount == 0 {
                    emptyListState
                } else {
                    List(selection:recordSelection) {
                        if store.searchText.isEmpty {
                            ForEach(store.visibleRecords) { record in
                                recordRow(record)
                            }
                        } else {
                            ForEach(store.searchMatches) { match in
                                recordRow(match.record,match:match)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .contentMargins(.bottom,76,for:.scrollContent)
                    .environment(\.defaultMinListRowHeight,54)
                    .onKeyPress(.return) {
                        guard store.panel == nil,!searchFocused, store.selectedRecords.count == 1,
                              let record = store.selectedRecords.first, store.canManage(record) else { return .ignored }
                        store.titleEditor = record
                        return .handled
                    }
                    .onCommand(#selector(NSText.selectAll(_:))) { if store.panel == nil {store.selectAllVisible()} }
                }
            }
            .readerArrival(store.location)
            .onReceive(NotificationCenter.default.publisher(for:.searchLibrary)) { _ in searchFocused = true }

            if store.selectedRecords.count > 1 {
                VStack(alignment:.leading,spacing:7) {
                    Divider()
                    HStack {
                        Text("已选 \(store.selectedRecords.count) 条").font(.caption.weight(.medium))
                        Spacer()
                        Button { store.select(nil) } label: { Image(systemName:"xmark").frame(width:20,height:20) }
                            .buttonStyle(.borderless).help("取消选择").accessibilityLabel("取消选择")
                    }
                    HStack(spacing:10) { RecordGroupActions(records:store.selectedRecords) }.controlSize(.small)
                }
                .padding(.horizontal,14).padding(.vertical,9)
                .transition(reduceMotion ? .identity : .move(edge:.bottom).combined(with:.opacity))
            }
        }
        .background(Color(nsColor:.controlBackgroundColor).opacity(0.35))
        .animation(reduceMotion ? nil : AppMotion.reveal,value:store.selectedRecords.count > 1)
    }

    @ViewBuilder private var emptyListState:some View {
        VStack(spacing:10) {
            if !store.searchText.isEmpty || hasStatusFilter {
                Image(systemName:"magnifyingglass").font(.system(size:24)).foregroundStyle(.tertiary)
                Text("没有匹配的录音").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Button("清除筛选") {
                    store.query = ""
                    store.filter = "全部记录"
                }.buttonStyle(.link).font(.caption)
            } else if store.location == .archive {
                Image(systemName:"archivebox").font(.system(size:24)).foregroundStyle(.tertiary)
                Text("暂无归档录音").font(.callout).foregroundStyle(.secondary)
            } else if case .folder = store.location {
                Image(systemName:"folder").font(.system(size:24)).foregroundStyle(.tertiary)
                Text("此文件夹暂无录音").font(.callout).foregroundStyle(.secondary)
                Button("导入到此文件夹",action:store.chooseAudio).buttonStyle(.link).font(.caption)
            } else {
                Image(systemName:"waveform").font(.system(size:24)).foregroundStyle(.tertiary)
                Text("暂无录音").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .padding(20)
    }

    private func recordRow(_ record:MeetingRecord,match:SearchMatch? = nil)->some View {
        Group {
            if let match {
                SearchResultRow(match:match)
            } else {
                RecordRow(record:record,showFolderBadge:!isInsideSpecificFolder,chosen:store.selectedIds.contains(record.id))
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .frame(height:50)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count:2).onEnded {
            if store.canManage(record) { store.titleEditor = record }
        })
        .tag(record.id)
        .draggable(record.id)
        .contextMenu {
            let selection = store.contextRecords(for:record)
            RecordGroupActions(records:selection)
            if selection.count == 1 {
                Divider()
                Button("在访达中显示") { NSWorkspace.shared.open(URL(fileURLWithPath:record.archiveDir)) }
                if record.hasTranscript && !record.isArchived {
                    Button("生成 AI 纪要") { store.generateSummary(record.id) }.disabled(!store.canManage(record))
                }
            }
        }
    }
}

struct RecordRow:View {
    let record:MeetingRecord
    var showFolderBadge:Bool = true
    var chosen:Bool = false
    @Environment(\.backgroundProminence) private var prominence
    private var selected:Bool {prominence == .increased}

    var body:some View {
        HStack(alignment:.top,spacing:9) {
            Image(systemName:record.isBusy ? "waveform.path" : "waveform")
                .font(.system(size:13,weight:.medium))
                .foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : (record.isBusy ? Color.orange : Color.indigo.opacity(0.85)))
                .frame(width:18,height:18)
                .scaleEffect(chosen ? 1.16 : 1)
                .motion(AppMotion.selection,when:chosen)
                .padding(.top,1)
                .accessibilityHidden(true)

            VStack(alignment:.leading,spacing:4) {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(record.title)
                        .font(.system(size:13,weight:.semibold))
                        .lineLimit(1)
                        .help(record.title)
                    Spacer(minLength:4)
                    statusBadge
                }

                HStack(spacing:5) {
                    Text(record.dateLabel).lineLimit(1).layoutPriority(1)
                    if record.duration > 0 {
                        Text("·")
                        Text(clockString(record.duration)).monospacedDigit().fixedSize()
                    }
                    Spacer(minLength:4)
                    if showFolderBadge {
                        Text(record.folderName)
                            .font(.system(size:11)).help(record.folderName)
                            .foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.secondary)
                            .lineLimit(1)
                    }
                }
                .font(.system(size:11))
                .foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.secondary)
            }
            .offset(x:chosen ? 3 : 0)
            .padding(.trailing,3)
            .motion(AppMotion.selection,when:chosen)
        }
        .fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var statusBadge:some View {
        if record.isBusy {
            Text("转写中").font(.system(size:10,weight:.medium)).foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.orange).fixedSize()
        } else if record.status == "failed" || record.status == "original_archived" {
            Image(systemName:"exclamationmark.circle.fill")
                .font(.system(size:11))
                .foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.red)
                .help("转写失败")
                .accessibilityLabel("转写失败")
        } else if record.hasSummary {
            Image(systemName:"sparkles")
                .font(.system(size:11))
                .foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.indigo)
                .help("已生成会议纪要")
                .accessibilityLabel("已生成会议纪要")
        } else if record.hasTranscript {
            Text("待纪要").font(.system(size:10)).foregroundStyle(selected ? Color(nsColor:.alternateSelectedControlTextColor) : Color.secondary).fixedSize()
        }
    }
}

struct EmptyLibraryView:View {
    @EnvironmentObject var store:LibraryStore
    var importAction:()->Void
    var body:some View {
        VStack(spacing:18) {
            Image(systemName:"waveform.badge.plus").font(.system(size:56,weight:.light)).foregroundStyle(.indigo)
            Text("记录工作、生活与灵感").font(.system(size:27,weight:.semibold))
            Text("拖入录音或视频，生成逐字稿与分场景笔记。\n技能生成的记录也会出现在这里。")
                .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(5)
            HStack(spacing:12) {
                Button(action:store.newRecording) { Label("新建录音",systemImage:"record.circle") }.buttonStyle(.glassProminent).tint(.red)
                Button(action:importAction) { Label("导入录音",systemImage:"plus") }.buttonStyle(.glass)
            }.controlSize(.large).padding(.top,6)
            Text("M4A、MP3、WAV、MP4、FLAC 等").font(.caption).foregroundStyle(.tertiary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
struct WelcomeView:View {
    @EnvironmentObject var store:LibraryStore
    var body:some View {
        VStack(spacing:24) {
            Image(systemName:"waveform").font(.system(size:60,weight:.light)).foregroundStyle(.indigo)
            VStack(spacing:10) {
                Text("你的会议资料库").font(.largeTitle.weight(.semibold))
                Text("原始录音、逐字稿、AI 纪要，共同保存在指定文件夹。")
                    .foregroundStyle(.secondary)
            }
            Label("MeetingNotes Mac",systemImage:"folder").font(.body.weight(.medium)).padding(16).background(.quaternary.opacity(0.4),in:RoundedRectangle(cornerRadius:12))
            Button("选择资料库文件夹",action:store.grantLibraryAccess).buttonStyle(.glassProminent).controlSize(.large)
            Text("只需授权一次。此后 App 与技能共用这份资料库。")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

// One fixed track for tags and diagnostics. Changes never insert a row above playback.
private struct RecordingStatusRow:View {
    @EnvironmentObject private var store:LibraryStore
    let record:MeetingRecord
    let transcript:Transcript?
    @State private var details=false

    private var warning:String? {
        if transcript?.truncated == true {
            return (["部分片段未恢复 · 手动生成时可选择仅总结有效部分"] + (transcript?.warnings ?? [])).joined(separator:"\n")
        }
        return transcript?.warnings.first { $0.hasPrefix("已自动处理") }
    }
    var body:some View {
        HStack(spacing:10) {
            if record.tags.isEmpty {
                Spacer(minLength:0)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing:6) {
                        ForEach(record.tags,id:\.self) { tag in
                            Button {store.query = "";store.openLocation(.tag(tag))} label:{Label(tag,systemImage:"tag")}
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }.frame(height:26)
                }.scrollIndicators(.hidden)
            }
            if record.isArchived {
                Button("恢复到全部记录") { store.setArchived(record,archived:false) }
                    .disabled(!store.canManage(record)).help("这条录音已归档")
            }
            if record.isBusy {
                ProgressView().controlSize(.small)
                Text(record.stage).font(.callout).help(record.stage+" · 完成后自动关闭转写服务")
            } else if record.status == "failed" || record.status == "original_archived" {
                let error=record.error ?? (record.status == "original_archived" ? "已保存录音，尚未提交转写" : "转写失败")
                Button {details=true} label:{Label("转写异常",systemImage:"exclamationmark.triangle").foregroundStyle(.red)}
                    .buttonStyle(.plain).help(error).popover(isPresented:$details) { message(error) }
                Button("重新转写") { store.retryTranscription(record.id) }.buttonStyle(.glass)
            } else if let warning {
                let partial=transcript?.truncated == true
                Button {details=true} label:{
                    Label(partial ? "部分片段未恢复" : warning.components(separatedBy:"，").first ?? warning,
                          systemImage:partial ? "exclamationmark.triangle" : "waveform.badge.checkmark")
                        .font(.caption).foregroundStyle(partial ? Color.orange : Color.secondary)
                        .lineLimit(1).frame(maxWidth:170,alignment:.trailing).fixedSize(horizontal:true,vertical:false)
                }.buttonStyle(.plain).help(warning).accessibilityLabel(warning)
                    .popover(isPresented:$details) { message(warning) }
            }
        }.lineLimit(1)
        .onChange(of:record.id) { _,_ in details=false }
    }
    private func message(_ text:String)->some View {
        ScrollView { Text(text).lineLimit(nil).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
            .frame(width:300).frame(maxHeight:160).fixedSize(horizontal:false,vertical:true).padding()
    }
}

struct MeetingDetailView:View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var store:LibraryStore
    let detail:MeetingDetail
    @StateObject private var player = Playback()
    @State private var tab = "转写"
    @State private var speakerFilter = "全部"
    @State private var transcriptQuery = ""
    @State private var following = true
    @State private var timeline = TranscriptTimeline()
    private var record:MeetingRecord { detail.record }
    private var isSummarizing:Bool { store.summarizing.contains(record.id) }
    private var speakers:[String] { (detail.transcript?.speakers ?? record.speakers).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var segments:[TimedSpeech] {
        timeline.entries.filter {
            (speakerFilter == "全部" || $0.segment.speaker == speakerFilter) && (transcriptQuery.isEmpty || libraryMatch($0.segment.text,transcriptQuery) != nil)
        }
    }
    private var playingId:String? { timeline.entry(at:player.position)?.id }
    private func renameSpeaker(_ key:String) {
        store.speakerToRename = SpeakerRenameTarget(archiveId:record.id,key:key,name:record.speakerNames[key] ?? key)
    }
    var body:some View {
        VStack(spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:7) {
                        Text(record.title).font(.system(size:24,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.86).frame(height:32)
                            .onTapGesture(count:2) { if store.canManage(record) { store.titleEditor = record } }
                            .help(record.title+" · 双击重命名录音")
                            .contextMenu {
                                Button("重命名…") { store.titleEditor = record }.disabled(!store.canManage(record))
                                Button("复制名称") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(record.title,forType:.string)
                                }
                            }
                    }
                    Spacer()
                    Menu { RecordLifecycleActions(record:record) } label: {
                        Label(record.isArchived ? "归档管理" : "管理",systemImage:record.isArchived ? "archivebox.fill" : "ellipsis.circle")
                    }.menuStyle(.borderlessButton).fixedSize().padding(.top,4)
                    Menu {
                        Button("导出会议纪要 Markdown") { store.exportFile("纪要") }.disabled(!record.hasSummary)
                        Button("导出逐字稿 TXT") { store.exportFile("txt") }.disabled(!record.hasTranscript)
                        Button("导出字幕 SRT") { store.exportFile("srt") }.disabled(!record.hasTranscript)
                        Button("导出结构化 JSON") { store.exportFile("json") }.disabled(!record.hasTranscript)
                        Divider();Button("显示归档文件夹",action:store.revealArchive)
                    } label: { Label("导出",systemImage:"square.and.arrow.up") }.menuStyle(.borderlessButton).fixedSize().padding(.top,4)
                }
                HStack(spacing:8) {
                    Text(record.folderName).help(record.folderName);Text("·");Text(record.dateLabel).fixedSize();Text("·");Text(record.sourceLabel)
                    if record.hasSummary { Label(SummaryRoute.sourceLabel(record.summarySource),systemImage:"sparkles").foregroundStyle(.indigo) }
                }.font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(height:18).padding(.top,-6)
                RecordingStatusRow(record:record,transcript:detail.transcript)
                    .frame(height:26)
                AudioPlayerCard(player:player,recordID:record.id,speakers:speakers,names:record.speakerNames,speakerFilter:$speakerFilter,editSpeakers:{store.namesEditor=record},editSpeaker:renameSpeaker)
                RecordingToolbar(
                    record:record,tab: $tab,
                    scene: Binding(get: { store.sceneFor(record.id) }, set: { store.setChoice(record.id,scene:$0) }),
                    mode: Binding(get: { store.depthFor(record.id) }, set: { store.setChoice(record.id,mode:$0) }),
                    hasSummary: record.hasSummary, canGenerate: record.hasTranscript,
                    archived: record.isArchived, busy: isSummarizing,
                    edit: { store.minutesDraft=detail.minutesMarkdown }, reset: { store.temporaryRoutes[record.id]=nil;store.setChoice(record.id,reset:true) },
                    generate: { store.generateSummary(record.id) }
                ).id(record.id).padding(.top,-6)
            }.padding(.horizontal,24).padding(.top,20)
            Divider()
            if let jump = store.searchJump,!jump.hit.snippet.isEmpty,jump.recordId == record.id,jump.hit.field == .minutes,tab == "AI 纪要" {
                highlightSearch(jump.hit.snippet,query:jump.hit.term ?? jump.query).font(.callout)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,24).padding(.vertical,12)
                    .background(.indigo.opacity(0.06))
            }
            ZStack(alignment:.topLeading) {
                if tab == "转写" { transcriptionView.transition(.opacity) }
                else if tab == "AI 纪要" { summaryView.transition(.opacity) }
                else { chaptersView.transition(.opacity) }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .motion(AppMotion.reading,when:tab)
            .readerArrival(record.id,lift:0)
        }
        .background(Color(nsColor:.textBackgroundColor))
        .onAppear { timeline = TranscriptTimeline(detail.transcript);player.load(record.audioPath,duration:record.duration,id:record.id);applySearchJump() }
        .onChange(of:record.id) { _,_ in
            timeline = TranscriptTimeline(detail.transcript);player.load(record.audioPath,duration:record.duration,id:record.id);speakerFilter = "全部";transcriptQuery = ""
            applySearchJump()
        }
        .onChange(of:store.showRecorder) { _,shown in if shown {player.pause()} }
        .onDisappear {player.pause()}
        .onChange(of:detail.transcript) { _,value in timeline = TranscriptTimeline(value);speakerFilter="全部" }
        .onChange(of:record.audioPath) { _,path in player.load(path,duration:record.duration,id:record.id) }
        .onChange(of:record.duration) { _,duration in player.load(record.audioPath,duration:duration,id:record.id) }
        .onChange(of:store.searchJump) { previous,current in
            if current == nil,let previous,previous.recordId == record.id,
               previous.hit.field == .transcript,transcriptQuery == (previous.hit.term ?? previous.query) {
                transcriptQuery = ""
            }
            applySearchJump()
        }
    }
    private func applySearchJump() {
        guard let jump = store.searchJump,jump.recordId == record.id else { return }
        switch jump.hit.field {
        case .transcript:
            tab = "转写";speakerFilter = "全部";transcriptQuery = jump.hit.term ?? jump.query
            if let start = jump.hit.start { player.seek(start) }
        case .minutes: tab = "AI 纪要"
        default: break
        }
    }
    private var transcriptionView:some View {
        VStack(spacing:0) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("在逐字稿中查找",text:$transcriptQuery).disabled(store.panel != nil || store.showRecorder).textFieldStyle(.plain).frame(maxWidth:300)
                Spacer();Text("\(segments.count) 段发言").foregroundStyle(.secondary)
                Toggle(isOn:$following) { Image(systemName:"text.line.first.and.arrowtriangle.forward") }.toggleStyle(.button).help("播放时跟随当前发言；手动定位始终同步文字")
            }.font(.callout).padding(.horizontal,24).padding(.vertical,11)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:10) {
                        if segments.isEmpty {
                            ContentUnavailableView(record.isBusy ? "正在转写录音" : "暂无匹配的发言",systemImage:record.isBusy ? "waveform.path" : "text.magnifyingglass",description:Text(record.isBusy ? "可先播放录音，逐字稿完成后会自动出现在这里。" : "调整搜索词或发言人筛选。"))
                        }
                        ForEach(segments) { speech in
                            SpeechRow(speech:speech,index:speakers.firstIndex(of:speech.segment.speaker) ?? 0,
                                name:record.speakerNames[speech.segment.speaker] ?? speech.segment.speaker,
                                active:playingId == speech.id,position:player.position,query:transcriptQuery,
                                seek:player.seek,rename:{renameSpeaker(speech.segment.speaker)},canEdit:store.canManage(record) && !record.isArchived,edit:{
                                    if let i=timeline.entries.firstIndex(where:{$0.id==speech.id}) {
                                        player.pause()
                                        store.segmentEditor=SegmentRequest(record:record,segment:speech.segment,index:i,speakers:speakers.contains(speech.segment.speaker) ? speakers : speakers+[speech.segment.speaker])
                                    }
                                }).id(speech.id)
                        }
                    }.padding(.horizontal,12).padding(.top,4).padding(.bottom,76)
                }
                .onAppear { if let id = playingId { proxy.scrollTo(id,anchor:.center) } }
                .onChange(of:playingId) { _,id in
                    if following,player.isPlaying,!player.isScrubbing,let id,segments.contains(where:{$0.id == id}) {
                        withAnimation(reduceMotion ? nil : AppMotion.reveal) { proxy.scrollTo(id,anchor:.center) }
                    }
                }
                .onChange(of:player.seekRevision) { _,_ in
                    guard let target = timeline.entry(at:player.position) else { return }
                    if !segments.contains(where:{$0.id == target.id}) { speakerFilter = "全部";transcriptQuery = "" }
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(target.id,anchor:.center)
                    }
                }
            }
        }
    }
    private var summaryView:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let summary = detail.structured {
                    if let id = summary.summaryMode,let mode = SummaryMode(rawValue:id) {
                        Label(["当前版本",summary.sceneSelection == "智能识别" ? "智能识别" : nil,summary.scene,mode.label].compactMap{$0}.joined(separator:" · "),systemImage:"doc.text").font(.caption).foregroundStyle(.secondary)
                    }
                    StructuredSummaryView(summary:summary,recordID:record.id)
                }
                else if !detail.minutesMarkdown.isEmpty { MarkdownBody(text:detail.minutesMarkdown) }
                else {
                    VStack(spacing:14) {
                        Image(systemName:"sparkles").font(.system(size:34)).foregroundStyle(.indigo)
                        Text(isSummarizing ? "正在整理会议重点" : "选择场景与总结深度").font(.title2.weight(.semibold))
                        Text("智能识别会根据内容选择合适的整理方式。\n逐字稿保留不变，可随时回听核对。").foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(5)
                    }.frame(maxWidth:.infinity).padding(.vertical,55)
                }
            }.padding(24).padding(.bottom,52).frame(maxWidth:960,alignment:.leading).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private var chaptersView:some View {
        ScrollView {
            if !detail.chapters.isEmpty {
                VStack(alignment:.leading,spacing:25) {
                    ForEach(detail.chapters) { chapter in
                        HStack(alignment:.top,spacing:18) {
                            Button(clockString(chapter.start)) { player.seek(chapter.start) }.font(.callout.monospacedDigit()).buttonStyle(.glass)
                            VStack(alignment:.leading,spacing:9) { Text(chapter.title).font(.headline);Text(chapter.summary).font(.system(size:14)).foregroundStyle(.secondary).lineSpacing(6).textSelection(.enabled) }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(24).padding(.bottom,52)
            } else {
                ContentUnavailableView("按主题回到会议现场",systemImage:"list.bullet.rectangle",description:Text("生成 AI 纪要后，这里会显示可点击回听的主题章节。"))
                    .padding(.top,55)
                Button("生成纪要与章节") { store.generateSummary() }.buttonStyle(.glassProminent).disabled(!record.hasTranscript || isSummarizing)
            }
        }
    }
}
struct SpeechRow:View {
    let speech:TimedSpeech;let index:Int;let name:String;let active:Bool;let position:Double;let query:String
    var seek:(Double)->Void;var rename:()->Void;let canEdit:Bool;let edit:()->Void
    private var segment:SpeechSegment { speech.segment }
    var body:some View {
        HStack(alignment:.top,spacing:14) {
            Text(String(index+1)).font(.system(size:12,weight:.semibold)).frame(width:30,height:30).background(speakerColor(index).opacity(0.14),in:RoundedRectangle(cornerRadius:9)).foregroundStyle(.primary)
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:10) {
                    Text(name).font(.system(size:13,weight:.semibold)).lineLimit(1).contentShape(Rectangle())
                        .onTapGesture(count:2,perform:rename).help("双击修改这位发言人的姓名")
                        .contextMenu { Button("修改姓名…",action:rename) }
                        .accessibilityAction(named:Text("修改姓名")) { rename() }
                    Button(clockString(segment.start)) { seek(segment.start) }.font(.system(.caption,design:.monospaced)).buttonStyle(.plain).foregroundStyle(.secondary).help("跳到这段发言")
                    if segment.needsReview { Label("归属待核对",systemImage:"person.crop.circle.badge.questionmark").font(.caption2).foregroundStyle(.orange) }
                    Image(systemName:"speaker.wave.2.fill").font(.caption).foregroundStyle(.indigo).opacity(active ? 1 : 0).accessibilityHidden(!active).motion(AppMotion.feedback,when:active)
                    Spacer()
                    Button(action:edit){Image(systemName:"square.and.pencil")}.buttonStyle(.borderless).help("校对文字、更改发言人或重新识别本段").accessibilityLabel("校对发言").disabled(!canEdit)
                }
                TimedTranscriptText(speech:speech,position:active ? position : nil,query:query,seek:seek).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(.horizontal,12).padding(.vertical,10).background {
            RoundedRectangle(cornerRadius:12).fill(active ? Color.indigo.opacity(0.055) : .clear)
                .motion(AppMotion.feedback,when:active)
        }
    }
}

private struct RecordingToolbar: View {
    @EnvironmentObject var store:LibraryStore
    let record:MeetingRecord
    @Binding var tab: String
    @Binding var scene: NoteScene
    @Binding var mode: SummaryMode
    let hasSummary: Bool
    let canGenerate: Bool
    let archived: Bool
    let busy: Bool
    let edit: () -> Void
    let reset: () -> Void
    let generate: () -> Void

    @State private var showingOptions = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            let tabs=["转写","AI 纪要","章节"]
            HStack(spacing:2) {
                ForEach(tabs,id: \.self) { name in
                    Button {tab=name} label:{
                        Text(name).font(.system(size:13,weight:.semibold))
                            .foregroundStyle(tab == name ? Color.primary : Color.secondary)
                            .motion(AppMotion.feedback,when:tab)
                            .frame(width:name == "AI 纪要" ? 74 : 54,height:32)
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(tab == name ? .isSelected : [])
                }
            }
            .background(alignment:.leading) {
                // A single glass surface travels between the fixed button hit areas.
                Color.clear
                    .frame(width:tab == "AI 纪要" ? 74 : 54,height:32)
                    .glassEffect(.regular.tint(.indigo.opacity(0.14)),in:Capsule())
                    .offset(x:tab == "转写" ? 0 : tab == "AI 纪要" ? 56 : 132)
                    .motion(AppMotion.selection,when:tab)
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            if tab == "AI 纪要" {
                ViewThatFits(in: .horizontal) {
                    tools(compact: false, iconOnly: false).fixedSize()
                    tools(compact: true, iconOnly: false).fixedSize()
                    tools(compact: true, iconOnly: true).fixedSize()
                }
            } else if busy {
                ProgressView().controlSize(.small)
                Text("正在归纳…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(height: 48)
        .onChange(of: tab) { _,_ in showingOptions = false }
    }

    private func tools(compact: Bool, iconOnly: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            if hasSummary {
                Button(action: edit) {
                    HStack(spacing: 5) {
                        Image(systemName: "pencil")
                        if !compact { Text("编辑") }
                    }.frame(minWidth: 24, minHeight: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("编辑纪要").help("编辑当前纪要").disabled(busy)
                Divider().frame(height: 16)
            }
            Menu {
                Button("跟随默认设置"){store.temporaryRoutes[record.id]=nil}
                Button("本地模型"){store.temporaryRoutes[record.id] = .local}
                if let folder=record.filingFolder,store.cloud.policy(folder) == .local {
                    Text("此文件夹仅允许本地处理")
                } else {
                    ForEach(CloudService.allCases,id:\.self){ service in
                        Menu(service.label) {
                            let ids=store.cloud.models(service)
                            if ids.isEmpty {Text("请先在设置中配置服务")}
                            ForEach(ids,id:\.self){ id in
                                let option=store.cloud.makeRoute(service,id)
                                Button {store.temporaryRoutes[record.id]=option} label:{
                                    if store.route(record)==option {Label(id,systemImage:"checkmark")} else {Text(id)}
                                }
                            }
                        }
                    }
                }
            } label:{
                let route=store.route(record)
                HStack(spacing:3){
                    Image(systemName:route == .local ? "desktopcomputer" : "cloud")
                    if !compact {Text(route.display).lineLimit(1).frame(maxWidth:130)}
                }
            }.menuStyle(.borderlessButton).fixedSize().disabled(busy).help("当前模型 · \(store.route(record).display)（仅此录音）")
            optionsButton(compact: compact)
            if busy {
                ProgressView().controlSize(.small).accessibilityLabel("正在生成纪要")
                if !iconOnly { Text("生成中…").foregroundStyle(.secondary) }
            } else {
                Button(action: generate) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                        if !iconOnly { Text(hasSummary ? "重新生成" : "生成纪要") }
                    }.fontWeight(.medium).frame(minHeight: 19)
                }
                .buttonStyle(.glassProminent)
                .accessibilityLabel(hasSummary ? "重新生成" : "生成纪要")
                .help(hasSummary ? "按所选场景和深度生成新版本" : "生成纪要")
                .disabled(!canGenerate || archived)
            }
        }
    }

    private func optionsButton(compact: Bool) -> some View {
            Button { showingOptions.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    if !compact {
                        Text(scene.rawValue)
                        Text("·").foregroundStyle(.tertiary)
                        Text(mode.label)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                }
                .padding(.horizontal, compact ? 8 : 11).frame(height: 28)
                .glassEffect(.regular.interactive(),in:Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("生成选项")
            .accessibilityValue(scene.rawValue + "，" + mode.label)
            .help("生成选项 · " + scene.rawValue + " · " + mode.label)
            .disabled(busy || archived)
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) { self.options }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("生成选项").font(.headline)
                Spacer()
                Button("恢复默认", action: reset).buttonStyle(.link).font(.callout)
            }
            Picker("内容场景", selection: $scene) {
                ForEach(NoteScene.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("总结深度")
                Picker("总结深度", selection: $mode) {
                    ForEach(SummaryMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                Text(mode.hint).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("仅用于这条录音的下次生成").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { showingOptions = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 310)
    }
}
