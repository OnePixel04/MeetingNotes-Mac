import SwiftUI

struct RecordLifecycleActions:View {
    let record:MeetingRecord
    var body:some View { RecordGroupActions(records:[record]) }
}
struct RecordGroupActions:View {
    @EnvironmentObject var store:LibraryStore
    let records:[MeetingRecord]
    private var enabled:Bool { !records.isEmpty && records.allSatisfy(store.canManage) }
    var body:some View {
        if records.count == 1, let record = records.first {
            Button("重命名…",systemImage:"pencil") { store.titleEditor = record }.disabled(!enabled)
        }
        Button("移到文件夹…",systemImage:"folder") {
            store.folderEditor = FolderEditorRequest(records:records)
        }.disabled(!enabled)
        if let record = records.first,records.count == 1 {
            Button("编辑标签…",systemImage:"tag") { store.tagEditor = record }.disabled(!enabled)
        }
        if !records.isEmpty,records.allSatisfy(\.isArchived) {
            Button(records.count > 1 ? "恢复所选" : "恢复到全部记录",systemImage:"arrow.uturn.backward") { store.setArchived(records,archived:false) }.disabled(!enabled)
            if store.location == .archive {
                Button(records.count > 1 ? "删除所选…" : "彻底删除…",systemImage:"trash",role:.destructive) { store.deletionCandidate = DeletionRequest(records:records) }.disabled(!enabled)
            }
        } else {
            Button(records.count > 1 ? "归档所选" : "归档录音",systemImage:"archivebox") { store.setArchived(records,archived:true) }.disabled(!enabled)
        }
    }
}
struct MultipleSelectionView:View {
    @EnvironmentObject var store:LibraryStore
    let records:[MeetingRecord]
    private var archived:Bool { records.allSatisfy(\.isArchived) }
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            Image(systemName:"checkmark.circle.fill").font(.system(size:38)).foregroundStyle(.indigo)
            VStack(alignment:.leading,spacing:8) {
                Text("已选择 \(records.count) 条录音").font(.system(size:27,weight:.semibold))
                Text("总时长 \(clockString(records.reduce(0){$0+$1.duration})) · \(archived ? "已归档" : "本地资料库")").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing:14) { RecordGroupActions(records:records) }.controlSize(.large)
            if !records.allSatisfy(store.canManage) {
                Label("所选录音仍在处理中，完成后即可批量管理。",systemImage:"clock").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(records) { record in
                        HStack(spacing:12) {
                            Image(systemName:"waveform").foregroundStyle(.indigo)
                            VStack(alignment:.leading,spacing:4) {
                                Text(record.title).font(.body.weight(.medium)).lineLimit(2)
                                Text(record.project).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer();Text(clockString(record.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(.vertical,13)
                        Divider()
                    }
                }
            }.frame(maxHeight:360)
            Text("Shift 连选 · ⌘ 点选增减 · 在左侧列表中按 ⌘A 全选").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength:0)
        }.padding(40).frame(maxWidth:800,alignment:.leading).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Color(nsColor:.textBackgroundColor))
    }
}
struct PermanentDeleteSheet:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    let request:DeletionRequest
    @State private var remaining:[MeetingRecord] = []
    @State private var confirmation = ""
    @State private var deleting = false
    @State private var error:String?
    @FocusState private var focused:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:17) {
            Label(remaining.count > 1 ? "彻底删除这 \(remaining.count) 条录音？" : "彻底删除这条录音？",systemImage:"trash").font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    ForEach(remaining) { record in Text(record.title).font(.headline).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading) }
                }
            }.frame(maxHeight:120)
            Text("将永久删除本资料库中的录音副本、逐字稿、所有纪要版本及记录，无法从 App 恢复。导入前的源文件保留。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TextField("输入“删除”以确认",text:$confirmation).textFieldStyle(.roundedBorder).focused($focused)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if deleting { ProgressView().controlSize(.small) }
                Spacer();Button("取消",role:.cancel) { dismiss() }.disabled(deleting)
                Button("彻底删除",role:.destructive) {
                    deleting = true
                    Task {
                        do {
                            let result = try await store.permanentlyDelete(remaining)
                            if result.failed.isEmpty { dismiss() }
                            else {
                                remaining.removeAll { result.deletedIds.contains($0.id) }
                                error = "已删除 \(result.deletedIds.count) 条，\(remaining.count) 条未完成："+(result.failed.first?.error ?? "请重试")
                                confirmation = "";deleting = false
                            }
                        }
                        catch { self.error = error.localizedDescription;deleting = false }
                    }
                }.buttonStyle(.glassProminent).tint(.red).disabled(confirmation != "删除" || deleting)
            }
        }.padding(26).frame(width:480).onAppear { remaining = request.records;focused = true }
    }
}

struct SectionTitle:View {
    var text:String; var icon:String
    var body:some View { Label(text,systemImage:icon).font(.system(size:19,weight:.semibold)).foregroundStyle(.primary).labelStyle(.titleAndIcon) }
}
struct StructuredSummaryView:View {
    let summary:SummaryDocument
    let recordID:String
    var body:some View {
        VStack(alignment:.leading,spacing:26) {
            VStack(alignment:.leading,spacing:14) {
                SectionTitle(text:summary.kind.headings.overview,icon:"sparkles")
                Text(summary.overview).font(.system(size:15)).lineSpacing(7).textSelection(.enabled)
                if !summary.keywords.isEmpty {
                    ViewThatFits(in:.horizontal) {
                        HStack { ForEach(summary.keywords.prefix(7),id:\.self) { tag in keyword(tag) } }
                        Text(summary.keywords.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !summary.infoRows.isEmpty {
                VStack(spacing:0) {
                    ForEach(Array(summary.infoRows.enumerated()),id:\.offset) { index,pair in
                        if index > 0 { Divider() }
                        infoRow(pair.0,pair.1)
                    }
                }.background(.quaternary.opacity(0.25),in:RoundedRectangle(cornerRadius:12)).overlay { RoundedRectangle(cornerRadius:12).stroke(.quaternary,lineWidth:1) }
            }
            if !summary.topics.isEmpty {
                VStack(alignment:.leading,spacing:17) {
                    SectionTitle(text:summary.kind.headings.topics,icon:"text.bubble")
                    ForEach(Array(summary.topics.enumerated()),id:\.offset) { _,topic in
                        VStack(alignment:.leading,spacing:8) {
                            if let title = topic.title { Text(title).font(.system(size:15,weight:.semibold)) }
                            Text(topic.summary ?? topic.text ?? "").font(.system(size:14)).lineSpacing(6).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
            if !summary.decisions.isEmpty {
                VStack(alignment:.leading,spacing:13) {
                    SectionTitle(text:summary.kind.headings.decisions,icon:"checkmark.seal")
                    ForEach(Array(summary.decisions.enumerated()),id:\.offset) { _,decision in
                        HStack(alignment:.top,spacing:9) { Image(systemName:"checkmark.circle.fill").foregroundStyle(.teal).padding(.top,2);Text(decision.text ?? decision.summary ?? decision.title ?? "").lineSpacing(5).textSelection(.enabled) }
                    }
                }
            }
            if !summary.actions.isEmpty {
                VStack(alignment:.leading,spacing:14) {
                    SectionTitle(text:summary.kind.headings.actions,icon:"checklist")
                    ForEach(Array(summary.actions.enumerated()),id:\.offset) { _,item in
                        HStack(alignment:.top,spacing:12) {
                            TaskCheck(recordID:recordID,item:item)
                            VStack(alignment:.leading,spacing:8) {
                                Text(item.task ?? "").font(.body.weight(.medium)).textSelection(.enabled)
                                HStack(spacing:16) {
                                    if let owner = item.owner,!owner.isEmpty,owner != "未明确" { Label(owner,systemImage:"person") }
                                    if let due = item.due,!due.isEmpty,due != "未明确" { Label(due,systemImage:"calendar") }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.padding(14).background(.quaternary.opacity(0.25),in:RoundedRectangle(cornerRadius:12))
                    }
                }
            }
            if !summary.questions.isEmpty {
                VStack(alignment:.leading,spacing:12) {
                    SectionTitle(text:summary.kind.headings.questions,icon:"questionmark.bubble")
                    ForEach(summary.questions,id:\.self) { text in Text("• "+text).foregroundStyle(.secondary).lineSpacing(5).textSelection(.enabled) }
                }
            }
        }
    }
    private func keyword(_ text:String)->some View { Text(text).font(.caption).padding(.horizontal,10).padding(.vertical,5).background(.indigo.opacity(0.07),in:Capsule()).foregroundStyle(.indigo) }
    private func infoRow(_ label:String,_ value:String)->some View {
        HStack(alignment:.top,spacing:14) { Text(label).foregroundStyle(.secondary).frame(width:90,alignment:.leading);Text(value).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.font(.callout).padding(13)
    }
}

struct MarkdownBody:View {
    var text:String
    private var lines:[String] { text.components(separatedBy:.newlines) }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            ForEach(Array(lines.enumerated()),id:\.offset) { _,line in
                if line.hasPrefix("# ") { Text(String(line.dropFirst(2))).font(.title.weight(.semibold)).padding(.bottom,8).textSelection(.enabled) }
                else if line.hasPrefix("## ") { Text(String(line.dropFirst(3))).font(.title3.weight(.semibold)).padding(.top,14).textSelection(.enabled) }
                else if line.hasPrefix("### ") { Text(String(line.dropFirst(4))).font(.headline).padding(.top,9).textSelection(.enabled) }
                else if line.hasPrefix("|") && !line.replacingOccurrences(of:" ",with:"").hasPrefix("|---") {
                    let cells = line.split(separator:"|",omittingEmptySubsequences:true).map{String($0).trimmingCharacters(in:.whitespaces)}
                    HStack(alignment:.top,spacing:14) {
                        ForEach(Array(cells.enumerated()),id:\.offset) { index,cell in Text(.init(cell)).font(.callout).frame(maxWidth:index==0 ? 150 : .infinity,alignment:.leading).textSelection(.enabled) }
                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary.opacity(0.25),in:RoundedRectangle(cornerRadius:8))
                }
                else if line.hasPrefix("|") { EmptyView() }
                else if !line.trimmingCharacters(in:.whitespaces).isEmpty {
                    Text(.init(line.hasPrefix("> ") ? String(line.dropFirst(2)) : line))
                        .font(.system(size:15)).foregroundStyle(line.hasPrefix("> ") ? .secondary : .primary).lineSpacing(7).textSelection(.enabled)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct ImportOptionsView:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    @State private var folder = "未分类"
    @State private var newFolder = ""
    @State private var createFolder = false
    @State private var speakers = 0
    @State private var scene:NoteScene?
    @State private var mode:SummaryMode?
    @State private var autoSummary = true
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            HStack {
                Label("导入录音",systemImage:"waveform.badge.plus").font(.title2.weight(.semibold))
                if !store.pendingImports.isEmpty { Text("\(store.pendingImports.count) 个文件").font(.caption).monospacedDigit() }
                Spacer()
                Button("选择文件…",action:store.pickAudio).buttonStyle(.glass).keyboardShortcut("o")
            }
            ZStack {
                if store.pendingImports.isEmpty {
                    Button(action:store.pickAudio) {
                        VStack(spacing:7) {
                            Image(systemName:"tray.and.arrow.down").font(.title2).foregroundStyle(.indigo)
                            Text("拖入音频或视频，或点击选择文件").font(.body.weight(.medium))
                        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:8) {
                            ForEach(store.pendingImports,id:\.self) { url in
                                HStack {
                                    Label(url.lastPathComponent,systemImage:"waveform").lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button {store.pendingImports.removeAll{$0 == url}} label:{Image(systemName:"xmark.circle.fill")}
                                        .buttonStyle(.plain).accessibilityLabel("移除 "+url.lastPathComponent)
                                }.font(.callout)
                            }
                        }.padding(12)
                    }
                }
            }.frame(maxWidth:.infinity).frame(height:98)
            .motion(AppMotion.feedback,when:store.pendingImports.isEmpty)
            .background(.indigo.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
            .dropDestination(for:URL.self) { urls,_ in store.addImports(urls) }
            Form {
                FolderPicker(folders:store.folders,folder:$folder,createNew:$createFolder,name:$newFolder)
                Picker("发言人数",selection:$speakers) { Text("自动估计").tag(0);ForEach(1...16,id:\.self) { Text("\($0) 人").tag($0) } }
                Toggle(store.cloud.online ? "完成后生成 AI 纪要（按联网权限）" : "完成后生成本地 AI 纪要",isOn:$autoSummary)
                Picker("内容场景",selection:Binding(get:{scene ?? store.settings.summaryScene},set:{scene=$0})) {
                    ForEach(NoteScene.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("总结深度",selection:Binding(get:{mode ?? store.settings.summaryMode},set:{mode=$0})) {
                    ForEach(SummaryMode.allCases,id:\.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented)
            }
            Text("保留原文件与文件名，先归档再转写；完成后自动关闭转写服务。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer();Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始转写") {
                    let files = store.pendingImports;store.settings.autoSummarize = autoSummary;store.saveSettings()
                    store.importFiles(files,project:createFolder ? newFolder.trimmingCharacters(in:.whitespacesAndNewlines) : folder,speakers:speakers==0 ? nil : speakers,scene:scene,mode:mode);dismiss()
                }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(store.pendingImports.isEmpty || createFolder && newFolder.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(26).frame(width:500)
            .onAppear { autoSummary = store.settings.autoSummarize; if let name = store.preferredFolder { folder = name } }
    }
}
struct SpeakerRenameTarget:Identifiable {
    var archiveId:String;var key:String;var name:String
    var id:String { archiveId+"-"+key }
}
struct SpeakerNameEditor:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    let target:SpeakerRenameTarget
    @State private var name = ""
    @State private var saving = false
    @State private var error:String?
    @FocusState private var nameFocused:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("修改发言人姓名").font(.title2.weight(.semibold))
            Text(target.key).font(.callout).foregroundStyle(.secondary)
            TextField("姓名",text:$name).textFieldStyle(.roundedBorder).focused($nameFocused).onSubmit(save)
            Text("此录音中这位发言人的所有名称会一并更新；清空可恢复匿名名称。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer();Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("保存",action:save).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(saving)
            }
        }.padding(26).frame(width:410).interactiveDismissDisabled(saving)
            .onAppear { name = target.name == target.key ? "" : target.name }
            .task {await Task.yield();if !Task.isCancelled {nameFocused=true}}
    }
    private func save() {
        guard !saving else { return };saving = true;error = nil
        Task {
            do { try await store.renameSpeaker(archiveId:target.archiveId,key:target.key,name:name);dismiss() }
            catch { self.error = error.localizedDescription;saving = false }
        }
    }
}
struct SpeakerEditor:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    let record:MeetingRecord
    @State private var title = ""
    @State private var names:[String:String] = [:]
    @State private var saving = false
    @State private var failure:String?
    private var fields:some View {
        Form {
            TextField("会议标题",text:$title)
            ForEach(record.speakers,id:\.self) { key in
                TextField(key,text:Binding(get:{names[key] ?? ""},set:{names[key] = $0}))
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            Text("标题与发言人").font(.title2.weight(.semibold))
            if record.speakers.count > 8 {
                ScrollView { fields.padding(4) }.frame(height:300)
            } else { fields }
            Text("姓名只更新显示标签，保留原始逐字稿和录音。").font(.caption).foregroundStyle(.secondary)
            if let failure {Text(failure).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)}
            HStack {
                Spacer()
                Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    saving=true
                    Task {
                        do { try await store.renameSpeakers(names,title:title,archiveId:record.id);dismiss() }
                        catch {failure=error.localizedDescription;saving=false}
                    }
                }.buttonStyle(.glassProminent)
            }
        }.padding(26).frame(width:490).disabled(saving).interactiveDismissDisabled(saving).onAppear { title = record.title;names = record.speakerNames }
    }
}
struct MinutesEditor:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    @State var text:String
    @State private var saving=false
    @State private var failure:String?
    @State private var originalJob:String?
    var body:some View {
        VStack(spacing:16) {
            HStack { Text("编辑会议纪要").font(.title2.weight(.semibold));Spacer();Text("保存为新版本").font(.caption).foregroundStyle(.secondary) }
            TextEditor(text:$text).font(.system(size:14,design:.monospaced)).padding(10).background(.quaternary.opacity(0.2),in:RoundedRectangle(cornerRadius:12))
            if let failure {Text(failure).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)}
            HStack {
                Spacer()
                Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存新版本") {
                    saving=true
                    Task {
                        do { try await store.saveMinutes(text,job:originalJob);dismiss() }
                        catch {failure=error.localizedDescription;saving=false}
                    }
                }.buttonStyle(.glassProminent).disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:760,height:600).onAppear {originalJob=store.detail?.record.jobId}.disabled(saving).interactiveDismissDisabled(saving)
    }
}

struct RecordingTitleEditor: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.closeLibraryPanel) private var dismiss
    let record: MeetingRecord
    @State private var draft: String
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(record: MeetingRecord) {
        self.record = record
        _draft = State(initialValue: record.title)
    }

    private var title: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var warning: String? {
        if title.isEmpty { return "请输入录音名称。" }
        if title.unicodeScalars.count > 200 { return "名称不能超过 200 个字符。" }
        if title.contains("/") || title.contains(":") || title.rangeOfCharacter(from: .controlCharacters) != nil {
            return "名称不能包含斜杠、英文冒号或换行。"
        }
        return nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("重命名录音", systemImage: "waveform").font(.title2.weight(.semibold))
            TextField("录音名称", text: $draft).focused($focused).controlSize(.large)
                .disabled(saving).onChange(of: draft) { _,_ in failure = nil }
            if let message = warning ?? failure {
                Text(message).font(.callout).foregroundStyle(.red)
            } else {
                Text("更新资料库名称和导出默认名，保留原始音频文件名。").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "保存中…" : "保存") {
                    let name = title
                    saving = true
                    Task {
                        do {
                            try await store.renameRecording(record, to:name)
                            dismiss()
                        } catch {
                            saving = false
                            failure = error.localizedDescription
                            focused = true
                        }
                    }
                }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || warning != nil || title == record.title)
            }
        }.padding(24).frame(width:440).interactiveDismissDisabled(saving)
            .task {await Task.yield();if !Task.isCancelled {focused=true}}
    }
}
