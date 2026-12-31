import Foundation
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

// One queue owns the converters, the time line and the file. Keep a short
// interleave window for differences in mic and system delivery latency.
final class MeetingTracks {
    private let url:URL
    private let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:2)!
    private var file:AVAudioFile?
    private var origin:Double?
    private var previous = [Int?](repeating:nil,count:2)
    private var pending = [[Float](),[Float]()]
    private var base = 0, written = 0, end = 0
    private(set) var paused = false
    private(set) var levels:[Float] = [0,0]
    private(set) var received = [false,false]
    var seconds:Double {Double(end)/16000}
    init(url:URL) throws {
        self.url = url
        var settings = Microphone.format
        settings[AVNumberOfChannelsKey] = 2
        file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
    }
    func put(_ values:[Float],at pts:Double,channel:Int,arrival:Double) throws {
        guard file != nil,!paused,!values.isEmpty,pts.isFinite else {return}
        if origin == nil {origin = min(pts,arrival)}
        var tick = base+Int(((pts-origin!)*16000).rounded())
        if let last = previous[channel],abs(tick-last)<48 {tick = last}
        if tick-end>16000*10 {throw BridgeFailure(message:"音频时间发生跳变，已停止并保留已有内容。")}
        previous[channel] = tick+values.count
        let offset = tick-written, first = max(0,-offset)
        guard first<values.count else {return}
        let size = offset+values.count
        if pending[channel].count<size {pending[channel].append(contentsOf:repeatElement(0,count:size-pending[channel].count))}
        pending[channel].replaceSubrange(max(0,offset)..<size,with:values[first...])
        end = max(end,tick+values.count)
        received[channel] = true
        let peak = values.reduce(Float.zero){max($0,abs($1))}
        levels[channel] = min(1,max(levels[channel],sqrt(peak)))
        if end-written>=16000 {try flush(end-written-12000)}
    }
    func readLevels()->[Float] {
        defer {levels = [0,0]}
        return levels
    }
    private func flush(_ count:Int) throws {
        guard let file,count>0 else {return}
        guard let block = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)),let channels=block.floatChannelData else {throw BridgeFailure(message:"录音缓冲区分配失败")}
        block.frameLength = AVAudioFrameCount(count)
        for c in 0...1 {
            let n = min(count,pending[c].count)
            if n>0 {
                pending[c].withUnsafeBufferPointer {channels[c].update(from:$0.baseAddress!,count:n)}
                pending[c].removeFirst(n)
            }
            if n<count {channels[c].advanced(by:n).update(repeating:0,count:count-n)}
        }
        try file.write(from:block)
        written += count
    }
    func pause() throws {
        paused = true
        try flush(end-written)
        levels = [0,0]
    }
    func resume() {
        base = end;origin = nil;previous = [nil,nil];paused = false
    }
    func finish() throws {
        guard file != nil else {return}
        defer {file?.close();file = nil}
        try flush(end-written)
        file?.close();file = nil
        // Keep the channel map in a RIFF chunk, independent of the filename.
        let handle = try FileHandle(forUpdating:url)
        defer {try? handle.close()}
        let length = try handle.seekToEnd()
        guard length < UInt64(UInt32.max)-16 else {throw BridgeFailure(message:"双路 WAV 达到长度上限。")}
        try handle.write(contentsOf:Data("M2CH\u{8}\0\0\0MIC0SYS1".utf8))
        try handle.seek(toOffset:4)
        let size = UInt32(length+8).littleEndian
        try handle.write(contentsOf:withUnsafeBytes(of:size){Data($0)})
        try handle.synchronize()
    }
}

final class MeetingAudio:NSObject,SCStreamOutput,SCStreamDelegate,@unchecked Sendable {
    private let io = DispatchQueue(label:"meeting.capture.audio",qos:.userInitiated)
    private var stream:SCStream?
    private let tracks:MeetingTracks
    private var converters:[Int:AVAudioConverter] = [:]
    private var ended = false
    private var failure:String?
    private var epoch:[Int:Double] = [:]
    private let output = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    init(url:URL) throws {tracks = try MeetingTracks(url:url)}
    func begin() async throws {
        let available = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
        guard let display = available.displays.first else {throw BridgeFailure(message:"没有可用显示器，无法采集系统音频。")}
        let filter = SCContentFilter(display:display,excludingApplications:[],exceptingWindows:[])
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.captureMicrophone = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48000;cfg.channelCount = 1
        cfg.width = 4;cfg.height = 4;cfg.minimumFrameInterval = CMTime(value:1,timescale:1)
        let capture = SCStream(filter:filter,configuration:cfg,delegate:self)
        // Register only audio outputs. No screen samples are requested or saved.
        try capture.addStreamOutput(self,type:.audio,sampleHandlerQueue:io)
        try capture.addStreamOutput(self,type:.microphone,sampleHandlerQueue:io)
        stream = capture
        try await capture.startCapture()
    }
    func stream(_ stream:SCStream,didStopWithError error:Error) {
        io.async {if !self.ended {self.failure = "会议音频采集中断。"+error.localizedDescription}}
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard !ended,failure==nil,!tracks.paused,(type == .audio || type == .microphone),
              sample.isValid,sample.dataReadiness == .ready,sample.numSamples>0,
              let desc=sample.formatDescription,let asbd=CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format=AVAudioFormat(streamDescription:asbd),format.sampleRate>0 else {return}
        let ch = type == .microphone ? 0 : 1
        do {
            let n = AVAudioFrameCount(sample.numSamples)
            guard let input=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:n) else {throw BridgeFailure(message:"音频输入格式无效")}
            input.frameLength = n
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample,at:0,frameCount:Int32(n),into:input.mutableAudioBufferList)
            guard status == noErr else {throw BridgeFailure(message:"音频采样失败（\(status)）")}
            if converters[ch]?.inputFormat != format {
                converters[ch] = AVAudioConverter(from:format,to:output)
                converters[ch]?.primeMethod = .none
                converters[ch]?.downmix = true
            }
            let capacity = AVAudioFrameCount(ceil(Double(n)*16000/format.sampleRate))+128
            guard let converter=converters[ch],let converted=AVAudioPCMBuffer(pcmFormat:output,frameCapacity:capacity) else {throw BridgeFailure(message:"音频格式转换不可用")}
            var used=false
            var err:NSError?
            let result = converter.convert(to:converted,error:&err) { _,flag in
                if used {flag.pointee = .noDataNow;return nil}
                used=true;flag.pointee = .haveData;return input
            }
            if let err {throw err}
            guard result != .error else {throw BridgeFailure(message:"音频转换失败")}
            guard converted.frameLength>0,let pcm=converted.floatChannelData else {return}
            let arrival = CMClockGetTime(CMClockGetHostTimeClock()).seconds-Double(n)/format.sampleRate
            let pts = sample.presentationTimeStamp.seconds
            if epoch[ch] == nil,pts.isFinite {epoch[ch] = abs(pts-arrival)>2 ? arrival-pts : 0}
            let adjusted = pts.isFinite ? pts+(epoch[ch] ?? 0) : arrival
            try tracks.put(Array(UnsafeBufferPointer(start:pcm[0],count:Int(converted.frameLength))),at:adjusted,channel:ch,arrival:arrival)
        } catch {failure = error.localizedDescription}
    }
    func stats()->(Double,[Float],String?) {io.sync{(tracks.seconds,tracks.readLevels(),failure)}}
    func pause() {io.sync{do {try tracks.pause()} catch {failure = error.localizedDescription}}}
    func resume() {io.sync{converters.removeAll();epoch.removeAll();tracks.resume()}}
    func finish()->String? {
        let message:String? = io.sync {
            ended=true
            do {try tracks.finish()} catch {return error.localizedDescription}
            if let failure {return failure}
            if !tracks.received[0] {return "未收到麦克风采样，请检查设备和权限。"}
            if !tracks.received[1] {return "未收到系统声音，请检查系统录音权限及播放设备。"}
            return nil
        }
        if let capture = stream {stream=nil;capture.stopCapture { _ in }}
        return message
    }
}
