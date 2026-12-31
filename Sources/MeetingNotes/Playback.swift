import SwiftUI
@preconcurrency import AVFoundation

@MainActor final class Playback: ObservableObject {
    @Published var position:Double = 0
    @Published var duration:Double = 0
    @Published var isPlaying = false
    @Published var speed:Float = 1
    @Published var waveform:[Float] = []
    @Published private(set) var seekRevision = 0
    @Published private(set) var isScrubbing = false
    private var seekPending = false
    private var player:AVPlayer?
    private var timer:Timer?
    deinit {timer?.invalidate()}
    private var currentPath = ""
    private var resumeKey=""
    private var lastSaved = -1.0
    func remember() {
        guard !resumeKey.isEmpty,duration>0,!isScrubbing else {return}
        let value=position>=duration-1 ? 0 : position
        if value != lastSaved {
            UserDefaults.standard.set(value,forKey:resumeKey)
            lastSaved=value
        }
    }
    func load(_ path:String,duration:Double,id:String) {
        guard currentPath != path else { self.duration = max(self.duration,duration); return }
        remember();resumeKey="resume."+id;lastSaved = -1
        player?.pause(); currentPath = path; position = 0; isPlaying = false; self.duration = duration
        waveform = []; seekRevision += 1; seekPending = false; isScrubbing = false
        player = AVPlayer(url:URL(fileURLWithPath:path))
        let saved=UserDefaults.standard.double(forKey:resumeKey)
        if saved>0 && saved<duration-1 {seek(saved)}
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval:0.15,repeats:true) { [weak self] _ in Task { @MainActor in
                guard let self,let player = self.player else { return }
                let time = player.currentTime().seconds
                if time.isFinite,!self.seekPending,!self.isScrubbing { self.position = time }
                if let d = player.currentItem?.duration.seconds,d.isFinite,d>0 { self.duration = d }
                if self.duration>0,self.position>=self.duration-0.05 { self.isPlaying = false;self.remember() }
                if self.isPlaying && abs(self.position-self.lastSaved)>3 {self.remember()}
            } }
        }
        Task.detached {
            var bins:[Float] = []
            do {
                let file = try AVAudioFile(forReading:URL(fileURLWithPath:path))
                let count:Int64 = 150, hop = max(1,file.length/count)
                guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:2048) else { return }
                for i in 0..<count {
                    file.framePosition = min(file.length-1,i*hop)
                    try file.read(into:buffer,frameCount:min(2048,AVAudioFrameCount(file.length-file.framePosition)))
                    if let samples = buffer.floatChannelData?[0] {
                        let n = Int(buffer.frameLength); var sum:Float = 0
                        for j in 0..<n { sum += samples[j]*samples[j] }
                        bins.append(sqrt(sum/Float(max(n,1))))
                    }
                }
                let peak = bins.max() ?? 1
                bins = bins.map { min(1,max(0.03,$0/max(peak,0.001))) }
            } catch { bins = [] }
            let result = bins
            await MainActor.run { if self.currentPath == path { self.waveform = result } }
        }
    }
    func toggle() {
        guard let player else { return }
        if isPlaying { pause() }
        else { if position>=duration-0.1 { seek(0) };player.playImmediately(atRate:speed);isPlaying = true }
    }
    func pause() { player?.pause();isPlaying = false;remember() }
    func seek(_ seconds:Double) {
        guard seconds.isFinite else { return }
        position = min(max(0,seconds),max(duration,0))
        remember();seekRevision += 1; seekPending = true
        let revision = seekRevision
        player?.seek(to:CMTime(seconds:position,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] _ in
            Task { @MainActor in if self?.seekRevision == revision { self?.seekPending = false } }
        }
    }
    func beginScrubbing() { isScrubbing = true }
    func endScrubbing() { isScrubbing = false;remember() }
    func setSpeed(_ value:Float) { speed = value; if isPlaying { player?.rate = value } }
}

struct AudioPlayerCard: View {
    @ObservedObject var player:Playback
    let recordID:String
    @EnvironmentObject var store:LibraryStore
    var speakers:[String]; var names:[String:String]
    @Binding var speakerFilter:String
    var editSpeakers:()->Void
    var editSpeaker:(String)->Void
    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:12) {
                Text(clockString(player.position)).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary).frame(width:56)
                GeometryReader { proxy in
                    Canvas { context,size in
                        if player.waveform.isEmpty {
                            let rect = CGRect(x:0,y:size.height/2-1,width:size.width,height:2)
                            context.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(.secondary.opacity(0.2)))
                        } else {
                            let width = size.width/CGFloat(player.waveform.count)
                            for (i,value) in player.waveform.enumerated() {
                                let h = max(3,CGFloat(value)*size.height)
                                let rect = CGRect(x:CGFloat(i)*width,y:(size.height-h)/2,width:max(1,width-2),height:h)
                                context.fill(Path(roundedRect:rect,cornerRadius:1.5),with:.color(Double(i)/Double(player.waveform.count) <= player.position/max(player.duration,1) ? .accentColor : .secondary.opacity(0.18)))
                            }
                        }
                    }
                    .overlay {
                        ForEach(store.review.marks[recordID] ?? []) { mark in
                            Capsule().fill(Color.orange).frame(width:3,height:19)
                                .position(x:proxy.size.width*mark.time/max(1,player.duration),y:14)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { value in
                        player.beginScrubbing();player.seek(Double(value.location.x/max(proxy.size.width,1))*player.duration)
                    }.onEnded { _ in player.endScrubbing() })
                    .accessibilityLabel("播放进度")
                    .accessibilityValue(clockString(player.position))
                    .accessibilityAdjustableAction { direction in
                        switch direction { case .increment: player.seek(player.position+5);case .decrement: player.seek(player.position-5);@unknown default: break }
                    }
                    .help("拖动定位音频与转写文字")
                }.frame(height:28)
                MarkButton(recordID:recordID,player:player).id(recordID)
                Text(clockString(player.duration)).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary).frame(width:56)
            }
            // Allocate real space for the transport. Keep four speaker shortcuts at the default minimum width.
            GeometryReader { proxy in
                let space = max(0,proxy.size.width-132)
                let badges = CGFloat(min(4,speakers.count))*30
                let side = min(max(space/2,badges+42),max(0,space-72))
                HStack(spacing:0) {
                    HStack(spacing:6) {
                        Menu {
                            Button("全部发言人") { speakerFilter = "全部" }
                            ForEach(speakers,id:\.self) { speaker in Button(names[speaker] ?? speaker) { speakerFilter = speaker } }
                            Divider();Button("编辑发言人姓名…",action:editSpeakers)
                        } label: {
                            HStack(spacing:6) {
                                Image(systemName:"person.2.wave.2").foregroundStyle(.indigo)
                                if side >= badges+100 {
                                    Text(speakerFilter == "全部" ? "发言人" : names[speakerFilter] ?? speakerFilter).font(.callout).lineLimit(1)
                                }
                            }
                        }.menuStyle(.borderlessButton)
                            .frame(maxWidth:side >= badges+100 ? min(132,side-badges) : 40)
                            .help(speakerFilter == "全部" ? "筛选或编辑发言人" : names[speakerFilter] ?? speakerFilter)
                            .accessibilityLabel("发言人筛选")
                        if side >= badges+42 {
                            ForEach(Array(speakers.prefix(4).enumerated()),id:\.element) { index,speaker in
                                SpeakerBadge(index:index,name:names[speaker] ?? speaker,selected:speakerFilter == speaker,
                                    filter:{speakerFilter = speakerFilter == speaker ? "全部" : speaker},edit:{editSpeaker(speaker)})
                            }
                        }
                    }.frame(width:side,alignment:.leading)
                    HStack(spacing:14) {
                        Button { player.seek(player.position-15) } label: { Image(systemName:"gobackward.15").font(.title3).frame(width:30,height:30).contentShape(Rectangle()) }.help("后退15秒")
                        Button { player.toggle() } label: { Image(systemName:player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width:32,height:32).contentShape(Rectangle()).contentTransition(.symbolEffect(.replace)).motion(AppMotion.feedback,when:player.isPlaying) }.keyboardShortcut(.space,modifiers:[]).disabled(store.showRecorder || store.panel != nil).help("播放 / 暂停")
                        Button { player.seek(player.position+15) } label: { Image(systemName:"goforward.15").font(.title3).frame(width:30,height:30).contentShape(Rectangle()) }.help("前进15秒")
                    }.buttonStyle(.plain).frame(width:132)
                    Menu {
                        ForEach([Float(0.75),1,1.25,1.5,2],id:\.self) { speed in Button(String(format:"%g ×",speed)) { player.setSpeed(speed) } }
                    } label: { Text(String(format:"%g ×",player.speed)).font(.callout.monospacedDigit()).frame(width:52) }.menuStyle(.borderlessButton).fixedSize().frame(width:space-side,alignment:.trailing)
                }
            }.frame(height:32)
        }
        .padding(.horizontal,16).padding(.vertical,12)
        .glassEffect(.regular,in:RoundedRectangle(cornerRadius:20))
    }
}
struct SpeakerBadge:View {
    let index:Int;let name:String;let selected:Bool
    var filter:()->Void;var edit:()->Void
    var body:some View {
        Text("\(index+1)").font(.system(size:10,weight:.semibold)).frame(width:24,height:24)
            .foregroundStyle(.primary)
            .background(speakerColor(index).opacity(selected ? 0.26 : 0.13),in:Circle())
            .overlay {if selected {Circle().strokeBorder(Color.primary.opacity(0.75),lineWidth:1.5)}}
            .accessibilityAddTraits(selected ? .isSelected : [])
            .scaleEffect(selected ? 1.08 : 1)
            .motion(AppMotion.selection,when:selected)
            .contentShape(Circle())
            .gesture(TapGesture(count:2).exclusively(before:TapGesture()).onEnded { value in
                switch value { case .first: edit();case .second: filter() }
            })
            .contextMenu { Button("修改姓名…",action:edit) }
            .help(name+" · 单击筛选，双击修改姓名")
            .accessibilityLabel("筛选"+name).accessibilityAddTraits(.isButton)
            .accessibilityAction { filter() }
            .accessibilityAction(named:Text("修改姓名")) { edit() }
    }
}
func speakerColor(_ index:Int)->Color { [Color.indigo,Color.pink,Color.teal,Color.orange,Color.purple,Color.blue][abs(index)%6] }
