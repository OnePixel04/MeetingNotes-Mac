import SwiftUI

struct SmartRuleEditor:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    @State var rule:SmartRule
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label("智能文件夹",systemImage:"folder.badge.gearshape").font(.title2.bold())
            Text("自动汇集符合全部条件的录音，不移动原文件。留空表示不限。").font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("名称",text:$rule.name)
                TextField("标题包含",text:$rule.title)
                TextField("发言人包含",text:$rule.speaker)
                select("所在文件夹",$rule.folder,store.folders)
                select("标签",$rule.tag,store.tags)
                select("来源",$rule.source,store.sources)
                select("纪要状态",$rule.status,["已生成纪要","待生成纪要"])
                Picker("导入时间",selection:$rule.days) {
                    Text("不限").tag(0)
                    ForEach([1,7,30,90],id:\.self) { Text("最近 \($0) 天").tag($0) }
                }
                Toggle("仅包含书签的录音",isOn:$rule.bookmarked)
            }.formStyle(.grouped)
            HStack {
                Text("匹配 \(store.records.filter{rule.matches($0,marked:store.marked($0.id))}.count) 条").foregroundStyle(.secondary)
                Spacer()
                Button("取消",role:.cancel){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存"){store.saveRule(rule)}.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    .disabled(rule.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || store.review.rules.contains{$0.id != rule.id && $0.name==rule.name})
            }
        }.frame(width:414,height:504).padding(20)
    }
    func select(_ label:String,_ choice:Binding<String>,_ values:[String])->some View {
        Picker(label,selection:choice) {
            Text("不限").tag("")
            ForEach(Set(values+[choice.wrappedValue]).subtracting([""]).sorted(),id:\.self){Text($0).tag($0)}
        }
    }
}

extension LibraryStore {
    func marked(_ id:String)->Bool {review.marks[id]?.isEmpty==false}
    var activeTasks:[TrackedTask] {
        let ids=Set(records.filter{!$0.isArchived}.map(\.id))
        return review.tasks.filter{!$0.hidden && ids.contains($0.recordID)}
    }
    func toggleTask(_ id:UUID) {
        changeReview {data in
            if let i=data.tasks.firstIndex(where:{$0.id==id}) {data.tasks[i].done.toggle()}
        }
    }
}
struct TaskCheck:View {
    @EnvironmentObject var store:LibraryStore
    let recordID:String
    let item:ActionItem
    var body:some View {
        if let task=store.review.tasks.first(where:{$0.recordID==recordID && $0.original==TrackedTask.key(item)}) {
            Button {
                if task.hidden {
                    store.changeReview {data in
                        if let i=data.tasks.firstIndex(where:{$0.id==task.id}) {data.tasks[i].hidden=false}
                    }
                } else {store.toggleTask(task.id)}
            } label: {
                Image(systemName:task.hidden ? "plus.circle" : task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? Color.teal : Color.secondary).font(.title3)
            }.buttonStyle(.plain).help(task.hidden ? "重新加入待办" : task.done ? "标为未完成" : "标为完成")
        }
    }
}
struct TaskBoard:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.closeLibraryPanel) var dismiss
    @State private var filter=0
    @State private var query=""
    @State private var editing:TrackedTask?
    var items:[TrackedTask] {
        store.activeTasks.filter { t in
            (filter==2 || (filter==1)==t.done) && (query.isEmpty || libraryMatch([t.task,t.owner,t.due].joined(separator:" "),query) != nil)
        }
    }
    var body:some View {
        VStack(spacing:14) {
            HStack {
                Label("待办事项",systemImage:"checklist").font(.title2.bold())
                Spacer()
                Button("完成"){dismiss()}.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField("搜索事项、负责人或期限",text:$query)
                Picker("状态",selection:$filter){Text("未完成").tag(0);Text("已完成").tag(1);Text("全部").tag(2)}.labelsHidden().pickerStyle(.segmented).frame(width:212)
            }
            List(items) { t in
                HStack(spacing:12) {
                    Button {store.toggleTask(t.id)} label:{Image(systemName:t.done ? "checkmark.circle.fill":"circle").font(.title2)}.buttonStyle(.borderless)
                    VStack(alignment:.leading,spacing:6) {
                        Text(t.task).strikethrough(t.done)
                        Text([t.owner,t.due].filter{!$0.isEmpty && $0 != "未明确"}.joined(separator:"  ·  ")).font(.caption).foregroundStyle(.secondary)
                        if let r=store.records.first(where:{$0.id==t.recordID}) {
                            Button(r.title){store.query="";store.openLocation(.all);store.select(r.id);store.showHit(SearchHit(field:.minutes,snippet:"",start:nil),record:r);dismiss()}.lineLimit(1).buttonStyle(.link)
                        }
                    }
                    Spacer()
                    Button("编辑"){editing=t}.buttonStyle(.borderless)
                        .popover(isPresented:Binding(get:{editing?.id == t.id},set:{if !$0 {editing=nil}})) {
                            TaskEditor(item:t).environmentObject(store)
                                .interactiveDismissDisabled()
                        }
                    Button {store.changeReview {data in if let i=data.tasks.firstIndex(where:{$0.id==t.id}) {data.tasks[i].hidden=true}}} label:{Image(systemName:"minus.circle")}.help("从待办移除，保留纪要原文").buttonStyle(.borderless)
                }.padding(.vertical,7)
            }.overlay{if items.isEmpty {ContentUnavailableView("没有匹配的待办",systemImage:"checklist")}}
            Text("汇总未归档录音的结构化纪要。编辑仅更新待办。重生成保留旧事项，措辞或人员变化时请核对重复项。").font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(width:620,height:500)
    }
}
struct TaskEditor:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @State var item:TrackedTask
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("编辑待办").font(.headline)
            Form {
                TextField("事项",text:$item.task,axis:.vertical).lineLimit(1...5)
                TextField("负责人",text:$item.owner)
                TextField("期限",text:$item.due)
            }
            HStack {
                Spacer();Button("取消",role:.cancel){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存"){
                    item.revised=true
                    if store.changeReview({data in if let i=data.tasks.firstIndex(where:{$0.id==item.id}) {data.tasks[i]=item}}){dismiss()}
                }.disabled(item.task.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:420)
    }
}
struct MarkButton:View {
    @EnvironmentObject var store:LibraryStore
    let recordID:String
    @ObservedObject var player:Playback
    @State private var open=false
    @State private var note=""
    @State private var time=0.0
    var marks:[Bookmark] {store.review.marks[recordID] ?? []}
    var body:some View {
        Button {
            time=player.position;open.toggle()
        } label: {
            Image(systemName:marks.isEmpty ? "bookmark":"bookmark.fill").frame(width:24,height:24)
        }.buttonStyle(.borderless).help("添加或查看书签").accessibilityLabel("录音书签")
        .popover(isPresented:$open){
            VStack(alignment:.leading,spacing:12) {
                Text("书签 · \(marks.count)").font(.headline)
                HStack {
                    Text(clockString(time)).monospacedDigit()
                    TextField("备注（可选）",text:$note)
                    Button("添加"){
                        if store.changeReview({data in
                            data.marks[recordID,default:[]].append(Bookmark(time:time,note:note))
                            data.marks[recordID]?.sort{$0.time<$1.time}
                        }) {note=""}
                    }.keyboardShortcut(.defaultAction)
                }
                if !marks.isEmpty {
                    Divider()
                    ScrollView {
                        ForEach(marks){mark in
                            HStack {
                                Button {player.seek(mark.time);open=false} label: {
                                    HStack {Text(clockString(mark.time)).monospacedDigit().foregroundStyle(.indigo);Text(mark.note.isEmpty ? "未命名书签":mark.note).lineLimit(2)}
                                }.buttonStyle(.plain)
                                Spacer()
                                Button {store.changeReview {data in data.marks[recordID]?.removeAll{$0.id==mark.id};if data.marks[recordID]?.isEmpty==true { data.marks[recordID]=nil }}} label:{Image(systemName:"trash")}.buttonStyle(.borderless).help("删除书签")
                            }.padding(.vertical,4)
                        }
                    }.frame(height:min(230,CGFloat(marks.count)*48))
                }
            }.padding(16).frame(width:330)
        }
    }
}
