import SwiftUI
import AppKit

struct RecordingStudio:View {
    @EnvironmentObject var store:LibraryStore
    @ObservedObject var mic:Microphone
    @ObservedObject var environment:EnvironmentManager
    @State private var folder = "未分类"
    @State private var title = ""
    @State private var speakers = 0
    @State private var summary = false
    @State private var drafts:[URL] = []
    @State private var trash = false
    @FocusState private var titleFocused:Bool
    @State private var busy = false
    @State private var showWarning = false
    @State private var mode = SummaryMode.detailed
    @State private var scene:NoteScene?
    private var preferences:RecordingPreferences {
        RecordingPreferences(folder:folder,title:title,speakers:speakers,summary:summary,mode:mode,scene:scene)
    }
    private func reopen(_ file:URL) {
        if let saved = RecordingPreferences.read(file) {
            title = saved.title;folder = store.folders.contains(saved.folder) ? saved.folder : "未分类"
            speakers = saved.speakers;summary = saved.summary;mode = saved.mode;scene = saved.scene
        }
        if !mic.active && mic.phase != .saved {mic.load(file)}
    }
    private var isIdle:Bool {mic.phase == .idle}
    private var ready:Bool {environment.transcriptionReady && !environment.isBusy}
    private var stateText:String {
        switch mic.phase {
        case .idle:return "准备就绪"
        case .requesting:return "正在准备录音设备"
        case .recording:return "录音中"
        case .paused:return "已暂停"
        case .saved:return busy ? "正在归档" : "已保存草稿"
        }
    }
    private var accent:Color {mic.phase == .recording ? .red : mic.phase == .paused ? .orange : .indigo}
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label("新建录音",systemImage:"mic.fill").font(.title2.bold())
                Spacer()
                if isIdle && !drafts.isEmpty {
                    Menu("草稿（\(drafts.count)）") {
                        ForEach(drafts,id:\.self) { url in
                            let label = RecordingPreferences.read(url)?.title ?? ""
                            Button(label.isEmpty ? url.deletingPathExtension().lastPathComponent : label+" · "+url.deletingPathExtension().lastPathComponent) {reopen(url)}
                        }
                    }.fixedSize()
                }
                if mic.phase != .requesting && !busy {
                    Button(action:store.foldRecorder) {Label("收起",systemImage:"arrow.down.right.and.arrow.up.left")}
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).keyboardShortcut("m",modifiers:[.command,.shift])
                }
                if let url = mic.file,mic.phase == .saved {
                    Button("在访达中查看") {NSWorkspace.shared.activateFileViewerSelecting([url])}.buttonStyle(.link)
                }
            }.frame(height:24)
            HStack(spacing:12) {
                sourceChoice(online:false,icon:"mic.fill",title:"现场录音",subtitle:"仅麦克风")
                sourceChoice(online:true,icon:"person.2.wave.2",title:"在线会议",subtitle:"麦克风 + 系统声音")
            }
            .background {
                GeometryReader { proxy in
                    let width = max(0,(proxy.size.width-12)/2)
                    let shape = RoundedRectangle(cornerRadius:13,style:.continuous)
                    HStack(spacing:12) {
                        shape.fill(.secondary.opacity(mic.dual ? 0.05 : 0))
                        shape.fill(.secondary.opacity(mic.dual ? 0 : 0.05))
                    }.motion(AppMotion.feedback,when:mic.dual)
                    Color.clear.frame(width:width,height:proxy.size.height)
                        .glassEffect(.regular.tint(.indigo.opacity(0.14)),in:shape)
                        .offset(x:mic.dual ? width+12 : 0)
                        .motion(AppMotion.selection,when:mic.dual)
                }.allowsHitTesting(false)
            }
            .accessibilityElement(children:.contain)
            .accessibilityLabel("录音来源")
            VStack(spacing:6) {
                HStack(spacing:7) {
                    Circle().fill(accent).frame(width:8,height:8)
                    Text(stateText).font(.callout.weight(.medium)).foregroundStyle(accent)
                }
                Text(clockString(mic.seconds)).font(.system(size:48,weight:.medium,design:.rounded)).monospacedDigit()
                // Reserve one lane for audio levels or actionable warnings, independent of input mode.
                VStack(spacing:4) {
                    let warning = mic.warning != nil || mic.silent || (!ready && isIdle)
                    let meters = mic.dual && mic.active
                    Canvas { context,size in
                        let dx = size.width/CGFloat(mic.samples.count)
                        for (i,value) in mic.samples.enumerated() {
                            let height = max(3,size.height*value)
                            let rect = CGRect(x:CGFloat(i)*dx,y:(size.height-height)/2,width:dx*0.56,height:height)
                            context.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(accent.opacity(value>0 ? 0.85 : 0.22)))
                        }
                    }.frame(height:warning ? 20 : meters ? 30 : 42).accessibilityHidden(true)
                    if warning {
                        statusLine.frame(maxWidth:.infinity,alignment:.leading).frame(height:32)
                    } else if meters {
                        HStack(spacing:20) {
                            inputMeter("麦克风",mic.inputs[0],.indigo)
                            inputMeter("系统声音",mic.inputs[1],.teal)
                        }
                    }
                }.frame(height:58)
                .help(mic.file?.lastPathComponent ?? stateText)
            }.frame(maxWidth:.infinity).padding(.vertical,16).padding(.horizontal,20)
            .background(accent.opacity(0.036),in:RoundedRectangle(cornerRadius:20))
            .motion(AppMotion.reveal,when:mic.phase)
            VStack(spacing:12) {
                TextField("录音标题（可选）",text:$title).textFieldStyle(.roundedBorder).focused($titleFocused)
                HStack {
                    Picker("保存到",selection:$folder) {
                        ForEach(store.folders,id:\.self) {Text($0).tag($0)}
                    }
                    Picker(mic.dual ? "远端人数" : "发言人数",selection:$speakers) {
                        Text("自动识别").tag(0)
                        ForEach(1...16,id:\.self) {Text("\($0) 人").tag($0)}
                    }.frame(width:188)
                }
                HStack {
                    Toggle("转写后生成 AI 纪要",isOn:$summary)
                    Spacer()
                    Menu {
                        Picker("场景",selection:Binding(get:{scene ?? store.settings.summaryScene},set:{scene=$0})) {
                            ForEach(NoteScene.allCases,id:\.self){Text($0.rawValue).tag($0)}
                        }
                        Picker("深度",selection:$mode) {
                            ForEach(SummaryMode.allCases,id:\.self){Text($0.label).tag($0)}
                        }
                    } label: {Text((scene ?? store.settings.summaryScene).rawValue+" · "+mode.label)}
                    .fixedSize().disabled(!summary).motion(AppMotion.feedback,when:summary)
                }
            }.disabled(busy)
            Divider()
            controls.controlSize(.large).frame(height:30)
        }
        .padding(24).frame(width:532)
        .onChange(of:store.showRecorder) { _,shown in
            if !shown {
                titleFocused=false
                showWarning=false
                if let file=mic.file {preferences.store(file)}
            }
        }
        .onAppear {
            if let preferred = store.preferredFolder,store.folders.contains(preferred) {folder = preferred}
            summary = store.settings.autoSummarize;mode = store.settings.summaryMode
            if let file=mic.file {reopen(file)}
            do {drafts = try RecordingDrafts.list(in:AppPaths.library)}
            catch {mic.warning = error.localizedDescription}
        }
        .task(id:store.showRecorder) {
            guard store.showRecorder, isIdle else {return}
            // AppKit positions the field editor in window coordinates.
            do {try await Task.sleep(for:.milliseconds(410))} catch {return}
            if isIdle && store.showRecorder {titleFocused = true}
        }
        .onChange(of:mic.file) { _,file in if let file,!busy {preferences.store(file)} }
        .onChange(of:preferences) { _,value in if let file=mic.file,!busy {value.store(file)} }

        .confirmationDialog("将这条草稿移至废纸篓？",isPresented:$trash,titleVisibility:.visible) {
            Button("移至废纸篓",role:.destructive) {
                guard let file = mic.file else {return}
                do {try FileManager.default.trashItem(at:file,resultingItemURL:nil);RecordingPreferences.clear(file);close()}
                catch {mic.warning = error.localizedDescription}
            }
            Button("取消",role:.cancel) {}
        }
    }
    private func sourceChoice(online:Bool,icon:String,title:String,subtitle:String)->some View {
        let chosen = mic.dual == online
        let shape = RoundedRectangle(cornerRadius:13,style:.continuous)
        return Button {
            guard isIdle, !chosen else {return}
            if mic.systemDenied {mic.systemDenied=false;mic.warning=nil}
            mic.dual=online
        } label: {
            HStack(spacing:10) {
                Image(systemName:icon).font(.system(size:18,weight:.medium))
                    .frame(width:28).foregroundStyle(chosen ? Color.indigo : Color.secondary)
                VStack(alignment:.leading,spacing:3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Image(systemName:chosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size:15)).foregroundStyle(chosen ? Color.indigo : Color.secondary.opacity(0.45))
                    .frame(width:18).accessibilityHidden(true)
            }
            .padding(.horizontal,13).frame(maxWidth:.infinity).frame(height:58)
            .contentShape(shape)
        }
        .buttonStyle(.plain).disabled(!isIdle)
        .motion(AppMotion.navigation,when:chosen)
        .help(online ? "同时录入麦克风、其他应用和通知声音。会议内静音仍会录到麦克风。" : "使用系统默认麦克风")
        .accessibilityLabel(title+"，"+subtitle)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
    @ViewBuilder private var statusLine:some View {
        if let message=mic.warning {
            HStack(spacing:8) {
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.callout).lineLimit(2).help(message)
                Spacer(minLength:0)
                Button("详情") {showWarning=true}
                    .popover(isPresented:$showWarning) {
                        Text(message).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            .frame(width:300,alignment:.leading).padding()
                    }
                if mic.systemDenied || mic.denied {
                    Button("打开权限设置") {
                        let pane=mic.systemDenied ? "Privacy_ScreenCapture" : "Privacy_Microphone"
                        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?"+pane)!)
                    }
                }
            }.buttonStyle(.link)
        } else if mic.silent {
            Label("暂未检测到声音，请检查系统输入设备。",systemImage:"mic.slash").foregroundStyle(.orange)
        } else if !ready && isIdle {
            Label("转写环境未就绪，可先保存录音",systemImage:"info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private func inputMeter(_ title:String,_ value:Float,_ color:Color)->some View {
        HStack(spacing:6) {
            Text(title).font(.caption)
            ProgressView(value:Double(value)).progressViewStyle(.linear).tint(color).frame(width:116)
        }
    }
    @ViewBuilder private var controls:some View {
        HStack(spacing:10) {
            if busy {
                ProgressView().controlSize(.small)
                Text("正在校验录音并提交转写…").foregroundStyle(.secondary)
                Spacer()
            } else if isIdle || mic.phase == .requesting {
                Button("取消") {close()}.keyboardShortcut(.cancelAction).disabled(!isIdle)
                Spacer()
                Button {Task {await mic.start()}} label: {Label("开始录音",systemImage:"record.circle.fill")}
                    .buttonStyle(.glassProminent).tint(.red).disabled(!isIdle)
            } else {
                if mic.active {
                    Button {if mic.phase == .paused {mic.resume()} else {mic.pause()}} label:{
                        Label(mic.phase == .paused ? "继续" : "暂停",systemImage:mic.phase == .paused ? "play.fill" : "pause.fill")
                    }
                    Spacer()
                    Button("停止") {mic.stop()}
                } else {
                    Button {trash = true} label:{Image(systemName:"trash")}.help("丢弃草稿")
                    Spacer()
                    Button("保留草稿") {if let file = mic.file {preferences.store(file)};close()}
                }
                Button {submit()} label:{
                    Label(mic.active ? "结束并转写" : "开始转写",systemImage:mic.active ? "stop.fill" : "waveform")
                }.buttonStyle(.glassProminent).disabled(!ready || mic.seconds <= 0)
            }
        }
    }
    private func close() {store.dismissRecorder()}
    private func submit() {
        mic.stop()
        guard !busy,let file = mic.file,mic.seconds>0 else {return}
        preferences.store(file)
        busy = true;store.recorderSubmitting = true
        Task {
            defer {busy=false;store.recorderSubmitting=false}
            do {
                try await store.transcribeDraft(file,folder:folder,title:title,speakers:speakers,summary:summary,scene:scene,mode:mode)
                close()
            } catch {mic.warning = error.localizedDescription}
        }
    }
}

// Toolbar and content live in different hosting views. Convert at presentation
// time so a moved, resized or customized window keeps the correct origin.
final class RecorderAnchor {
    weak var button:NSView?
    weak var canvas:NSView?
    @MainActor func origin(in size:CGSize)->CGPoint {
        guard let b=button,let c=canvas,let bw=b.window,let cw=c.window,
              b.bounds.width>0, c.bounds.height>0 else {
            return CGPoint(x:size.width-99,y:-26)
        }
        let point=b.convert(NSPoint(x:b.bounds.midX,y:b.bounds.midY),to:nil)
        let local=c.convert(cw.convertPoint(fromScreen:bw.convertPoint(toScreen:point)),from:nil)
        return CGPoint(x:local.x,y:c.isFlipped ? local.y : c.bounds.height-local.y)
    }
}

struct RecorderMarker:NSViewRepresentable {
    let anchor:RecorderAnchor
    let toolbar:Bool
    final class Marker:NSView {
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    func makeNSView(context:Context)->Marker {Marker()}
    func updateNSView(_ view:Marker,context:Context) {
        if toolbar {anchor.button=view} else {anchor.canvas=view}
    }
}

struct RecorderLayer:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    let mic:Microphone
    var anchor=RecorderAnchor()
    private var folded:Bool {store.recorderMode == .compact}
    private var visible:Bool {store.recorderMode != .closed}
    var body:some View {
        GeometryReader { proxy in
            let size = proxy.size
            let origin = anchor.origin(in:size)
            let flight = AnyTransition.scale(scale:0.05)
                .combined(with:.offset(x:origin.x-size.width/2,y:origin.y-size.height/2))
                .combined(with:.opacity)
            ZStack {
                Color.black.opacity(store.showRecorder ? 0.105 : 0)
                    .ignoresSafeArea(.container,edges:.top)
                    .contentShape(Rectangle())
                    .onTapGesture {store.foldRecorder()}
                    .allowsHitTesting(store.showRecorder)
                    .accessibilityHidden(true)
                    .animation(reduced ? nil : AppMotion.reveal,value:store.showRecorder)
                if visible {
                    RecorderSurface(mic:mic,folded:folded,progress:folded ? 1 : 0,size:size)
                        .animation(reduced ? nil : (folded ? AppMotion.fold : AppMotion.unfold),value:folded)
                        .frame(width:size.width,height:size.height)
                        .transition(reduced ? .identity : flight)
                        .zIndex(1)
                }
            }
            .animation(reduced ? nil : (visible ? AppMotion.present : AppMotion.dismiss),value:visible)
        }
        .allowsHitTesting(visible)
    }
}

// One persistent glass surface. Its geometry and the two content fades follow
// the same spring, even if the user reverses the gesture before it settles.
private struct RecorderSurface: View, Animatable {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let mic:Microphone
    let folded:Bool
    var progress:CGFloat
    let size:CGSize
    var animatableData:CGFloat {
        get {progress}
        set {progress=newValue}
    }
    private func blend(_ t:CGFloat)->Double {
        let x = min(1,max(0,t))
        return Double(x*x*(3-2*x))
    }
    var body:some View {
        let t = min(1,max(0,progress))
        let shape = RoundedRectangle(cornerRadius:24+3*t,style:.continuous)
        let height = 510-456*t
        let width = 532-60*t
        ZStack {
            RecordingStudio(mic:mic,environment:store.environment)
                .fixedSize()
                .disabled(folded).allowsHitTesting(!folded).accessibilityHidden(folded)
                .scaleEffect(1-0.28*t)
                .opacity(1-blend(t/0.52))
            CompactRecorder(mic:mic)
                .frame(width:472,height:54)
                .disabled(!folded).allowsHitTesting(folded).accessibilityHidden(!folded)
                .opacity(blend((t-0.38)/0.53))
        }
        .frame(width:width,height:height)
        .clipShape(shape)
        .background {
            if opaque {shape.fill(Color(nsColor:.windowBackgroundColor))}
            else {Color.clear.glassEffect(.regular,in:shape)}
        }
        .contentShape(shape)
        .position(x:size.width/2,y:size.height/2+(size.height/2-37)*t)
    }
}

struct CompactRecorder:View {
    @EnvironmentObject var store:LibraryStore
    @ObservedObject var mic:Microphone
    private var label:String {
        switch mic.phase {
        case .idle: return "待开始录音"
        case .requesting: return "正在准备"
        case .paused: return "已暂停"
        case .recording: return mic.dual ? "双路录音中" : "录音中"
        case .saved: return "录音已停止"
        }
    }
    @State private var hovering=false
    var body:some View {
        ZStack(alignment:.trailing) {
            Button(action:store.newRecording) {
                HStack(spacing:10) {
                    Image(systemName:mic.phase == .paused ? "pause.circle.fill" : mic.active ? "record.circle.fill" : mic.phase == .saved ? "checkmark.circle.fill" : "mic.fill")
                        .font(.title3).frame(width:22)
                        .foregroundStyle(mic.phase == .paused ? Color.orange : mic.active ? .red : .indigo)
                        .contentTransition(.symbolEffect(.replace))
                    Text(label).fontWeight(.medium).fixedSize()
                    Text(clockString(mic.seconds)).font(.body.monospacedDigit().weight(.semibold)).fixedSize()
                    Spacer(minLength:0)
                    if let warning=mic.warning {Text(warning).lineLimit(1).foregroundStyle(.orange).help(warning)}
                    else if mic.silent {Image(systemName:"mic.slash").foregroundStyle(.orange).help("暂未检测到声音")}
                    else if !mic.active {Text(mic.dual ? "在线会议" : "现场录音").foregroundStyle(.secondary)}
                }
                .padding(.leading,18).padding(.trailing,mic.active ? 188 : 20)
                .frame(maxWidth:.infinity).frame(height:54)
                .background(Color.primary.opacity(hovering ? 0.05 : 0),in:Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).help("展开录音面板 ⇧⌘M")
            .accessibilityHint("展开录音面板")
            .keyboardShortcut("m",modifiers:[.command,.shift])
            .onHover {hovering=$0}.motion(AppMotion.feedback,when:hovering)
            if mic.active {
                HStack(spacing:10) {
                    Button {if mic.phase == .paused {mic.resume()} else {mic.pause()}} label:{
                        Label(mic.phase == .paused ? "继续" : "暂停",systemImage:mic.phase == .paused ? "play.fill" : "pause.fill")
                    }
                    Button {mic.stop();store.newRecording()} label:{Label("停止",systemImage:"stop.fill")}.tint(.red)
                }.buttonStyle(.bordered).buttonBorderShape(.capsule).padding(.trailing,12)
            }
        }
        .motion(AppMotion.feedback,when:mic.phase)
    }
}
