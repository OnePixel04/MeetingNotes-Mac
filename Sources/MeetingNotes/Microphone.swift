import SwiftUI
@preconcurrency import AVFoundation

struct RecordingPreferences:Codable,Equatable {
    var folder:String
    var title:String
    var speakers:Int
    var summary:Bool
    var mode:SummaryMode
    var scene:NoteScene?
    static func key(_ file:URL)->String { "draftOptions."+file.path }
    static func read(_ file:URL)->Self? {
        guard let bytes = UserDefaults.standard.data(forKey:key(file)) else {return nil}
        return try? JSONDecoder().decode(Self.self,from:bytes)
    }
    func store(_ file:URL) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data,forKey:Self.key(file)) }
    }
    static func clear(_ file:URL) {UserDefaults.standard.removeObject(forKey:key(file))}
}

enum RecordingDrafts {
    static func directory(in library:URL) throws -> URL {
        let base = PathIdentity.resolve(library)
        let url = base.appendingPathComponent("录音草稿",isDirectory:true)
        let fm = FileManager.default
        if !fm.fileExists(atPath:url.path) {
            try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        let values = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory == true,values.isSymbolicLink != true,PathIdentity.resolve(url).path == url.path else {
            throw BridgeFailure(message:"录音草稿目录无效，请检查资料库。")
        }
        return url
    }
    static func list(in library:URL) throws -> [URL] {
        let dir = try directory(in:library)
        return try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)
            .filter { url in
                let flags = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                return url.pathExtension == "wav" && url.lastPathComponent.hasPrefix("录音 ") && flags?.isRegularFile == true && flags?.isSymbolicLink == false
            }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    static func newURL(in library:URL,dual:Bool=false) throws -> URL {
        let dir = try directory(in:library)
        let free = try dir.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free,free < 100_000_000 {throw BridgeFailure(message:"磁盘可用空间不足 100 MB，请先释放空间。")}
        let date = DateFormatter()
        date.locale = Locale(identifier:"en_US_POSIX");date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = (dual ? "录音 双路 " : "录音 ")+date.string(from:Date())
        for n in 1...100 {
            let url = dir.appendingPathComponent(base+(n==1 ? "" : " (\(n))")+".wav")
            do {try Data().write(to:url,options:.withoutOverwriting)}
            catch let error as CocoaError where error.code == .fileWriteFileExists {continue}
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
            return url
        }
        throw BridgeFailure(message:"无法创建录音，请重试。")
    }
    static func duration(_ url:URL) throws -> Double {
        let file = try AVAudioFile(forReading:url)
        let seconds = Double(file.length)/file.fileFormat.sampleRate
        guard seconds.isFinite,seconds > 0 else {throw BridgeFailure(message:"没有录到有效音频，请检查输入设备。")}
        return seconds
    }
    // Only remove a private staging file after verifying the final copy and its index.
    static func retire(_ url:URL, archiveID:String, library:URL) throws {
        let db = NativeLibrary(library:library)
        let row = try db.archive(archiveID)
        guard try list(in:library).contains(url),
              let raw = row["audio_path"] as? String,let hash = row["sha256"] as? String,
              row["source_path"] as? String == url.path,
              PathIdentity.resolve(URL(fileURLWithPath:raw)).path.hasPrefix(PathIdentity.resolve(library).appendingPathComponent("归档").path+"/"),
              try EnvironmentFiles.digest(URL(fileURLWithPath:raw)) == hash,try EnvironmentFiles.digest(url) == hash else {
            throw BridgeFailure(message:"未完成归档校验，录音草稿已保留。")
        }
        try FileManager.default.removeItem(at:url)
        RecordingPreferences.clear(url)
    }
}

@MainActor final class Microphone: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Phase { case idle, requesting, recording, paused, saved }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var file:URL?
    @Published private(set) var seconds:Double = 0
    @Published private(set) var samples = [CGFloat](repeating:0,count:86)
    @Published var warning:String?
    @Published var denied = false
    @Published var dual = false
    @Published var systemDenied = false
    @Published var inputs:[Float] = [0,0]
    private var capture:MeetingAudio?
    private var started = Date()
    private var device:AVAudioRecorder?
    private var timer:Timer?
    private var activity:NSObjectProtocol?
    private var ticks = 0
    var active:Bool {phase == .recording || phase == .paused}
    var silent:Bool {phase == .recording && seconds > 6 && (samples.max() ?? 0)<0.035}
    nonisolated(unsafe) static let format:[String:Any] = [
        AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:16000.0,AVNumberOfChannelsKey:1,
        AVLinearPCMBitDepthKey:16, AVLinearPCMIsFloatKey:false, AVLinearPCMIsBigEndianKey:false
    ]
    func start() async {
        guard phase == .idle else {return}
        phase = .requesting;warning = nil;denied = false;systemDenied = false
        let status = AVCaptureDevice.authorizationStatus(for:.audio)
        let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for:.audio) : status == .authorized
        guard phase == .requesting else {return}
        guard allowed else {
            phase = .idle;denied = true;warning = "麦克风未授权。请在系统设置中允许「会议记录」使用麦克风。";return
        }
        do {
            let url = try RecordingDrafts.newURL(in:AppPaths.library,dual:dual)
            file = url
            if dual {
                let session = try MeetingAudio(url:url)
                do {try await session.begin()} catch {
                    _ = session.finish()
                    systemDenied = true
                    throw BridgeFailure(message:"无法开始双路录音。请检查「屏幕与系统音频录制」权限。"+error.localizedDescription)
                }
                guard phase == .requesting else {_ = session.finish();return}
                capture = session;running();return
            }
            let recorder = try AVAudioRecorder(url:url,settings:Self.format)
            recorder.isMeteringEnabled = true;recorder.delegate = self
            guard recorder.prepareToRecord(),recorder.record() else {
                throw BridgeFailure(message:"无法开始录音，请检查系统声音输入设备和权限。")
            }
            device = recorder
            running()
        } catch {
            if let file,(try? RecordingDrafts.duration(file)) == nil {try? FileManager.default.removeItem(at:file)}
            file = nil;phase = .idle;warning = error.localizedDescription
        }
    }
    private func running() {
        phase = .recording;warning = nil;ticks = 0;started = Date()
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"正在录制会议")
        let pulse = Timer(timeInterval:0.08,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer = pulse;RunLoop.main.add(pulse,forMode:.common)
    }
    private func tick() {
        guard phase == .recording else {return}
        if let capture {
            let (elapsed,meters,error) = capture.stats()
            if let error {stop();warning = error;return}
            if elapsed == seconds && Date().timeIntervalSince(started)>8 {
                stop();warning = "未收到音频数据，已停止。请检查录制权限或输入设备。";return
            }
            if elapsed>seconds {started=Date()}
            seconds = elapsed;inputs = meters
            if seconds >= 64000 {stop();warning = "本段已接近 WAV 大小上限，已保存，请另开一段。";return}
            samples.removeFirst();samples.append(CGFloat(meters.max() ?? 0))
        } else if let device {
        guard device.isRecording else { stop();warning = "录音意外中断，请检查已保存的部分。";return }
        seconds = device.currentTime
        device.updateMeters()
        samples.removeFirst()
        samples.append(CGFloat(min(1,max(0,(device.averagePower(forChannel:0)+62)/56))))
        }
        ticks += 1
        if ticks%60 == 0,let file,let space = try? file.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,space < 50_000_000 {
            stop();warning = "磁盘空间不足，已停止录音。请释放空间后再转写。"
        }
    }
    private func rest() {
        timer?.invalidate();timer = nil
        if let activity {ProcessInfo.processInfo.endActivity(activity);self.activity = nil}
    }
    func pause() {
        guard phase == .recording else {return}
        if let capture {capture.pause();seconds = capture.stats().0;inputs = [0,0]}
        else if let device {seconds = device.currentTime;device.pause()}
        rest();phase = .paused
    }
    func resume() {
        guard phase == .paused else {return}
        if let capture {capture.resume();running();return}
        guard let device else {return}
        if device.record() {running()} else {stop();warning = "未能继续录制，已保存之前的录音。"}
    }
    func stop() {
        guard active else {return}
        let issue = capture?.finish();capture = nil;inputs = [0,0]
        rest();device?.delegate = nil;device?.stop();device = nil;phase = .saved
        if let file {load(file)}
        if let issue {warning = issue}
    }
    func load(_ url:URL) {
        guard !active,phase != .requesting else {return}
        file = url;phase = .saved;dual = url.lastPathComponent.hasPrefix("录音 双路 ");warning = nil
        do {seconds = try RecordingDrafts.duration(url)}
        catch {seconds = 0;warning = "音频为空或未完整写入。草稿仍在资料库中，可在访达中查看。"}
    }
    func close() {
        stop();rest();dual = false;systemDenied = false;phase = .idle;file = nil;warning = nil;denied = false
        seconds = 0;samples = .init(repeating:0,count:86)
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder:AVAudioRecorder,successfully flag:Bool) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self,let device = self.device,ObjectIdentifier(device)==identity else {return}
            self.stop();self.warning = "录音设备已停止。请检查已保存的部分。"
        }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder:AVAudioRecorder,error:Error?) {
        audioRecorderDidFinishRecording(recorder,successfully:false)
    }
}
