import SwiftUI
import AppKit

struct SettingsView:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @State private var vocabulary=[String:String]()
    @State private var page = "AI 纪要"
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                VStack(spacing:6) {
                    let pages=["AI 纪要","转写环境","识别词库","资料库与存储"]
                    VStack(spacing:6) {
                        ForEach(pages,id:\.self) { item in
                            Button {page=item} label:{
                                Label(item,systemImage:item == "识别词库" ? "character.book.closed" : item == "转写环境" ? "checkmark.circle" : item == "AI 纪要" ? "sparkles" : "externaldrive")
                                    .foregroundStyle(.primary)
                                    .fontWeight(page == item ? .semibold : .regular)
                                    .padding(.horizontal,10).frame(maxWidth:.infinity,alignment:.leading)
                                    .frame(height:38).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityAddTraits(page == item ? .isSelected : [])
                        }
                    }
                    .background(alignment:.top) {
                        Color.clear.frame(height:38)
                            .glassEffect(.regular.tint(.indigo.opacity(0.13)),in:RoundedRectangle(cornerRadius:12))
                            .offset(y:CGFloat(pages.firstIndex(of:page) ?? 0)*44)
                            .motion(AppMotion.selection,when:page)
                            .allowsHitTesting(false)
                    }
                    Spacer()
                    Text("会议记录 3.1.7\n开发人员：OnePixel04").font(.caption2).foregroundStyle(.tertiary).lineSpacing(4).frame(maxWidth:.infinity,alignment:.leading).padding(8)
                }.padding(12).frame(width:176)
                Divider()
                ZStack {
                    if page == "转写环境" {EnvironmentSettingsView(manager:store.environment)}
                    else if page == "AI 纪要" {AISettingsView()}
                    else if page == "识别词库" {VocabularyView(terms:$vocabulary)}
                    else {StorageSettingsView(manager:store.environment)}
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .motion(AppMotion.reading,when:page)
            }
            Divider()
            HStack {
                Spacer()
                Button("完成") {store.saveSettings();dismiss()}
                    .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
            }.padding(.horizontal,20).padding(.vertical,12)
        }
        .frame(width:820,height:606)
        .navigationTitle("会议记录设置")
        .background {
            // Keep Escape available when focus is on a sidebar button, not a text field.
            Button("关闭设置") {store.saveSettings();dismiss()}
                .keyboardShortcut(.cancelAction).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onDisappear {store.saveSettings();Task {await store.refresh()}}
    }
}
struct EnvironmentSettingsView:View {
    @EnvironmentObject var store:LibraryStore
    @ObservedObject var manager:EnvironmentManager
    var body:some View {
        Form {
            Section {
                VStack(alignment:.leading,spacing:10) {
                    Label(manager.summary,systemImage:manager.transcriptionReady ? "checkmark.circle.fill" : "shippingbox").font(.headline).foregroundStyle(manager.transcriptionReady ? .green : .primary)
                    Text("App 保持轻量。首次联网下载运行组件与约 6.6 GB 模型；后续检查与修复会复用已有文件。").font(.callout).foregroundStyle(.secondary)
                    if !manager.isBusy,!manager.checking,manager.phase != manager.summary {Text(manager.phase).font(.caption).foregroundStyle(.secondary)}
                    HStack {
                        Button("检查环境") {manager.check()}.disabled(manager.isBusy || manager.checking)
                        Button(manager.repairNeeded ? "一键修复环境" : "配置 / 修复环境") {manager.repair()}.buttonStyle(.borderedProminent).disabled(manager.isBusy || manager.checking || manager.checks.isEmpty || store.maintenanceBlocked)
                    }
                }.padding(.vertical,4)
            }
            if manager.checking || manager.isBusy {
                Section {
                    VStack(alignment:.leading,spacing:8) {
                        HStack {Text(manager.phase).font(.callout.weight(.medium));Spacer();if manager.isBusy {Button("取消") {manager.cancel()}}}
                        if let value = manager.progress {ProgressView(value:value)} else {ProgressView().controlSize(.small)}
                        if !manager.detail.isEmpty {Text(manager.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)}
                    }
                }
            }
            Section("检查结果") {
                ForEach(manager.checks) {check in
                    HStack(alignment:.top,spacing:10) {
                        Image(systemName:check.state == .ready ? "checkmark.circle.fill" : check.state == .repair ? "arrow.down.circle" : "exclamationmark.circle").foregroundStyle(check.state == .ready ? Color.green : check.state == .repair ? Color.accentColor : Color.orange)
                        VStack(alignment:.leading,spacing:4) {Text(check.title);Text(check.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)}
                    }.padding(.vertical,3)
                }
                if manager.checks.isEmpty {Text("正在读取设备、模型与下载源状态…").foregroundStyle(.secondary)}
            }
            if let error = manager.error {Section {Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled)}}
            Section {
                Button("深度校验模型文件（SHA256）") {manager.check(deep:true)}.disabled(manager.checking || manager.isBusy)
                if let date = manager.checkedAt {Text("上次检查："+date.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)}
                Text("检查不会加载转写模型。修复完成前会用本机合成的短音频验证实际转写、时间对齐与发言人组件。").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).task {manager.check()}
    }
}
struct AISettingsView:View {
    @EnvironmentObject var store:LibraryStore
    @State private var starting = false
    var provider:Binding<LocalProvider> {Binding(get:{store.settings.provider},set:{store.selectModelProvider($0)})}
    var body:some View {
        Form {
            Section {
                Picker("纪要引擎",selection:$store.cloud.online) {
                    Text("本地模型").tag(false)
                    Text("在线模型").tag(true)
                }.pickerStyle(.segmented)
                Text(store.cloud.online ? "文字将发送给所选在线服务，原始音频留在本机。技能仍使用各自模型。" : "本地处理。连接失败时不会自动转到在线服务。").font(.caption).foregroundStyle(.secondary)
            }
            Section("默认场景与总结深度") {
                Picker("内容场景",selection:$store.settings.summaryScene) {
                    ForEach(NoteScene.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of:store.settings.summaryScene) { _,_ in store.saveSettings() }
                Text("智能识别会根据转写内容选择场景。导入和重新生成时可单独调整，不影响其他录音。").font(.caption).foregroundStyle(.secondary)

                Picker("生成方式",selection:$store.settings.summaryMode) {
                    ForEach(SummaryMode.allCases,id: \.self) { mode in Text(mode.label).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden()
                .onChange(of:store.settings.summaryMode) { _,_ in store.saveSettings() }
                Text(store.cloud.online ? "当前模型保持不变，思考参数取决于模型支持情况。" : store.settings.summaryMode.hint).font(.callout)
                Text("适用于手动生成和转写后自动生成。模型支持时同步调整思考强度。").font(.caption).foregroundStyle(.secondary)
            }
            if store.cloud.online { CloudSettings() } else {
            Section("本地模型服务") {
                Picker("模型服务",selection:provider) {ForEach(LocalProvider.allCases) {Text($0.label).tag($0)}}
                HStack {
                    Image(systemName:store.modelsLoading ? "antenna.radiowaves.left.and.right" : store.models.isEmpty ? "circle.dashed" : "checkmark.circle.fill").foregroundStyle(store.models.isEmpty ? Color.secondary : .green)
                    Text(store.modelStatus).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if store.modelsLoading || starting {ProgressView().controlSize(.small)}
                }
                if store.settings.provider == .automatic,store.detectedServices.count > 1 {
                    Menu("切换已检测到的服务") {ForEach(store.detectedServices) {service in Button(service.provider.label+" · "+service.endpoint) {store.useDetectedService(service)}}}
                }
                Toggle(store.settings.service == .lmStudio ? "自动识别服务端口" : "使用默认服务地址",isOn:$store.settings.automaticEndpoint)
                    .onChange(of:store.settings.automaticEndpoint) {_,enabled in if enabled,store.settings.provider != .automatic,store.settings.service != .lmStudio {store.settings.endpoint = store.settings.service.defaultEndpoint}}
                TextField("接口地址",text:$store.settings.endpoint).disabled(store.settings.automaticEndpoint).onSubmit {Task {await store.connectModels()}}
                HStack {
                    Button("检测与刷新") {Task {await store.connectModels()}}
                    Button("打开模型管理器") {starting = true;Task {await store.openModelManager();starting = false}}.disabled(store.settings.service == .compatible)
                }.disabled(store.modelsLoading || starting)
                if let date = store.modelsCheckedAt {Text("上次检测："+date.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)}
                if let error = store.modelListError {Text(error).font(.caption).foregroundStyle(.orange)}
                Text("每次打开此页会重新检测。支持 Kapitsa、LM Studio、Ollama，以及提供 OpenAI 兼容接口的本地工具。").font(.caption).foregroundStyle(.secondary)
                Link("所选服务的安装与使用说明",destination:store.settings.service.website)
            }
            Section("用于归纳的模型") {
                Toggle("优先使用已加载模型",isOn:$store.settings.autoSelectLoaded)
                Picker("纪要模型",selection:$store.settings.model) {
                    if !store.models.contains(where:{$0.id == store.settings.model}) {Text(store.settings.model.isEmpty ? "请选择模型" : store.settings.model).tag(store.settings.model)}
                    ForEach(store.models) {Text($0.label+" · "+$0.availabilityLabel).tag($0.id)}
                }.disabled(store.models.isEmpty || store.modelsLoading)
                if store.settings.service == .compatible {
                    TextField("手动填写模型标识",text:Binding(get:{store.settings.model},set:{if store.settings.model != $0 {store.settings.model = $0;store.settings.autoSelectLoaded = false}}))
                }
                if store.settings.service == .lmStudio {Toggle("按需启动服务并加载所选模型",isOn:$store.settings.autoPrepareModel)}
                else {Text("复用所选服务的模型，模型的加载与切换方式由对应工具的设置决定。").font(.caption).foregroundStyle(.secondary)}
                Toggle("App 转写完成后自动生成纪要",isOn:$store.settings.autoSummarize)
                Text("Codex / Qoder 技能使用各自模型撰写纪要；App 使用此处选择的本地服务。").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("高级参数") {
                SecureField("API Token（可选）",text:$store.settings.apiKey)
                Picker("结构化输出",selection:$store.settings.outputFormat) {
                    Text("自动兼容").tag("auto");Text("JSON Schema").tag("json_schema");Text("JSON 对象").tag("json_object");Text("仅通过提示词").tag("prompt")
                }
                HStack {Text("温度");Slider(value:$store.settings.temperature,in:0...1,step:0.1)}
                Stepper("最大输出：\(store.settings.maxTokens)",value:$store.settings.maxTokens,in:1024...32768,step:1024)
                Stepper("上下文预算：\(store.settings.contextLength)",value:$store.settings.contextLength,in:8192...1048576,step:8192)
                if let window = store.models.first(where:{$0.id == store.settings.model})?.serverContext {
                    LabeledContent("服务报告的上下文",value:"\(window.formatted()) token")
                }
                Text("上下文同时容纳逐字稿和输出。支持时会读取服务实际窗口，长稿超出预算则自动分段。").font(.caption).foregroundStyle(.secondary)
            }
            }
        }.formStyle(.grouped).task(id:store.cloud.online ? "online" : store.settings.provider.rawValue) {if !store.cloud.online {await store.connectModels()}}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) {_ in if !store.cloud.online {Task {await store.connectModels()}}}
        .onDisappear {store.saveSettings()}
    }
}
struct StorageSettingsView:View {
    @EnvironmentObject var store:LibraryStore
    @ObservedObject var manager:EnvironmentManager
    @State private var uninstalling = false
    @State private var includeModels = false
    @State private var confirmation = ""
    @State private var clearing = false
    var body:some View {
        Form {
            Section("共享资料库") {
                Text(AppPaths.library.path).font(.callout).textSelection(.enabled)
                HStack {Button(store.ready ? "重新授权 / 选择资料库" : "选择资料库") {store.grantLibraryAccess();manager.check()}.disabled(store.maintenanceBlocked);Button("在访达中打开") {NSWorkspace.shared.open(AppPaths.library)}}.disabled(manager.isBusy)
                Text("原音、逐字稿、纪要与索引保存在资料库；App 与技能共同可见。切换文件夹不会搬移原来的资料。").font(.caption).foregroundStyle(.secondary)
            }
            Section("专属转写环境") {
                LabeledContent("运行组件",value:bytes(manager.runtimeBytes))
                LabeledContent("转写模型",value:bytes(manager.modelsBytes))
                LabeledContent("下载缓存",value:bytes(manager.cacheBytes))
                Button("清理下载缓存…") {clearing = true}.disabled(manager.isBusy || manager.checking)
                Text(AppPaths.runtime.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section {
                Button("卸载转写环境…",role:.destructive) {confirmation = "";includeModels = false;uninstalling = true}.disabled(manager.isBusy || manager.checking || store.maintenanceBlocked)
                Text("仅移除本 App 专属组件，可选删除转写模型。保留会议资料与外部模型工具及其模型，历史录音仍可查看和播放；重新转写前需再次配置。").font(.caption).foregroundStyle(.secondary)
            }
            if let error = manager.error {Text(error).font(.caption).foregroundStyle(.orange)}
        }.formStyle(.grouped)
        .confirmationDialog("清理下载缓存？",isPresented:$clearing,titleVisibility:.visible) {Button("清理缓存") {Task {await manager.clearCache()}}} message:{Text("保留已安装环境、模型和全部会议资料。")}
        .sheet(isPresented:$uninstalling) {
            VStack(alignment:.leading,spacing:18) {
                Text("卸载专属转写环境").font(.title2.weight(.semibold))
                Text("会议录音、逐字稿、纪要和归档索引会保留。Kapitsa、LM Studio、Ollama 等外部工具及其模型不受影响。").foregroundStyle(.secondary)
                Toggle("同时移除本 App 的转写模型（约 6.6 GB）",isOn:$includeModels)
                TextField("输入“卸载”确认",text:$confirmation)
                HStack {Spacer();Button("取消") {uninstalling = false};Button("卸载",role:.destructive) {Task {if await manager.uninstall(includeModels:includeModels,confirmation:confirmation) {uninstalling = false}}}.disabled(confirmation != "卸载" || manager.isBusy || store.maintenanceBlocked)}
                if manager.isBusy {ProgressView()}
                if let error = manager.error {Text(error).font(.caption).foregroundStyle(.orange)}
            }.padding(24).frame(width:470)
        }
    }
    func bytes(_ value:Int64)->String {ByteCountFormatter.string(fromByteCount:value,countStyle:.file)}
}
