import SwiftUI

struct FolderResult: Decodable { var name: String }
struct MoveResult: Decodable { var movedIds: [String]; var failed: [RecordDeletionFailure] }
struct FolderEditorRequest: Identifiable {
    var id = UUID()
    var records: [MeetingRecord]
}

struct FolderPicker: View {
    let folders: [String]
    @Binding var folder: String
    @Binding var createNew: Bool
    @Binding var name: String
    var body: some View {
        LabeledContent("保存到") {
            HStack(spacing:10) {
                Group {
                    if createNew {
                        TextField("文件夹名称",text:$name).textFieldStyle(.roundedBorder)
                    } else {
                        Picker("目标文件夹",selection:$folder) {
                            ForEach(folders,id:\.self) { folder in Label(folder,systemImage:"folder").tag(folder) }
                        }.labelsHidden()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Toggle("新建文件夹",isOn:$createNew).fixedSize()
            }.frame(height:28)
        }
    }
}

struct FolderEditor: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.closeLibraryPanel) private var dismiss
    let request: FolderEditorRequest
    @State private var folder = "未分类"
    @State private var createNew = false
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false

    private var isNew: Bool { request.records.isEmpty }
    private var target: String { (isNew || createNew ? name : folder).trimmingCharacters(in:.whitespacesAndNewlines) }

    private var sameFolder: Bool { !isNew && request.records.allSatisfy { $0.filingFolder == target } }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label(isNew ? "新建文件夹" : "移动 \(request.records.count) 条录音",systemImage:isNew ? "folder.badge.plus" : "folder")
                .font(.title2.weight(.semibold))
            Form {
                if isNew { TextField("文件夹名称",text:$name) }
                else { FolderPicker(folders:store.folders,folder:$folder,createNew:$createNew,name:$name) }
            }.disabled(saving)
            if !isNew { Text("原音、逐字稿和纪要会随录音移到新文件夹。").font(.caption).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(isNew ? "创建" : "移动") {
                    saving = true
                    Task {
                        do {
                            try await store.saveFolder(target,records:request.records)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }.keyboardShortcut(.defaultAction).disabled(target.isEmpty || sameFolder || saving)
            }
        }.padding(24).frame(width:440).interactiveDismissDisabled(saving)
            .onAppear { folder = request.records.first?.filingFolder ?? "未分类" }
    }
}

struct TagEditor: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.closeLibraryPanel) private var dismiss
    let record: MeetingRecord
    @State private var tags: [String] = []
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?

    private func add(_ tag: String) {
        let value = tag.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,tags.count < 20,!tags.contains(where:{$0.localizedCaseInsensitiveCompare(value) == .orderedSame}) else { return }
        tags.append(value)
        name = ""
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("编辑标签",systemImage:"tag").font(.title2.weight(.semibold))
            Text(record.title).foregroundStyle(.secondary).lineLimit(2)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:96),alignment:.leading)],alignment:.leading,spacing:7) {
                    ForEach(tags,id:\.self) { tag in
                        Button { tags.removeAll { $0 == tag } } label: { Label(tag,systemImage:"xmark.circle.fill").lineLimit(1) }
                            .buttonStyle(.bordered).help("移除 "+tag)
                    }
                }
            }.frame(maxHeight:112)
            HStack {
                TextField("输入标签",text:$name).onSubmit { add(name) }
                Button("添加") { add(name) }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || tags.count >= 20)
                Menu("常用标签") {
                    ForEach(store.suggestedTags.filter{!tags.contains($0)},id:\.self) { tag in Button(tag) { add(tag) } }
                }.fixedSize()
            }.disabled(saving)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("保存") {
                    add(name)
                    saving = true
                    Task {
                        do { try await store.saveTags(tags,record:record);dismiss() }
                        catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }.keyboardShortcut(.defaultAction).disabled(saving)
            }
        }.padding(24).frame(width:480).interactiveDismissDisabled(saving).onAppear { tags = record.tags }
    }
}

struct SearchResultRow: View {
    @EnvironmentObject var store: LibraryStore
    @State private var limit=3
    let match: SearchMatch
    let chosen: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            highlightSearch(match.record.title,query:store.searchText,selected:chosen).font(.system(size:13,weight:.medium)).lineLimit(1)
            Text([match.record.folderName,match.record.sourceLabel,match.record.isArchived ? "已归档" : match.record.dateLabel].joined(separator:" · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            ForEach(match.hits.prefix(limit)) { hit in hitButton(hit) }
            if match.hits.count>3 {
                Button(limit < match.hits.count ? "显示更多 · 共 \(match.hits.count) 处" : "收起结果") {
                    limit=limit<match.hits.count ? limit+12 : 3
                }.font(.caption).buttonStyle(.plain)
                    .foregroundStyle(chosen ? Color.primary : Color.indigo)
            }
        }.padding(.vertical,5)
            .accessibilityElement(children:.contain)
            .accessibilityAction(named:"打开第一个命中位置") {
                if let hit = match.hits.first { store.showHit(hit,record:match.record) }
            }
    }

    private func hitButton(_ hit:SearchHit) -> some View {
        let label: String
        if let start = hit.start { label = "逐字稿 · " + clockString(start) }
        else { label = hit.field.rawValue }
        let accessibility = "打开" + label + "，" + hit.snippet
        return Button {
            store.showHit(hit,record:match.record)
        } label: {
            VStack(alignment:.leading,spacing:2) {
                if hit.field != .metadata {
                    Text(label).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
                highlightSearch(hit.snippet,query:hit.field == .metadata ? store.searchText : (hit.term ?? store.searchText),selected:chosen).font(.caption).lineLimit(2)
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .multilineTextAlignment(.leading)
            .accessibilityLabel(Text(accessibility))
            .help("打开命中位置")
    }

}
