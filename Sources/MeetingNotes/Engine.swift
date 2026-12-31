import Foundation
import AppKit

enum AppPaths {
    static let runtime = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/meetingnotes-mac")
    static var library:URL {
        if let path = UserDefaults.standard.string(forKey:"libraryPath") { return URL(fileURLWithPath:path,isDirectory:true) }
        if let config = try? NativeLibrary.object(runtime.appendingPathComponent("storage.json")),let path = config["data_root"] as? String { return URL(fileURLWithPath:path,isDirectory:true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/MeetingNotes Mac",isDirectory:true)
    }
    static var state:URL { library.appendingPathComponent(".会议数据") }
    static var resources:URL { Bundle.main.resourceURL!.appendingPathComponent("Engine",isDirectory:true) }
    static let inbox = runtime.appendingPathComponent(".runtime/native-inbox",isDirectory:true)
}
struct BridgeFailure: LocalizedError { let message: String; var errorDescription: String? { message } }

final class Engine {
    static let shared = Engine()
    func call<T:Decodable>(_ action:String,_ arguments:[String:Any] = [:]) async throws -> T {
        let raw = try await callRaw(action,arguments)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self,from:JSONSerialization.data(withJSONObject:raw))
    }
    func callRaw(_ action:String,_ arguments:[String:Any] = [:]) async throws -> Any {
        if action == "library" || action == "detail" {
            return try await Task.detached(priority:.userInitiated) {
                let library = NativeLibrary()
                if action == "library" { return library.load() }
                return try library.detail(arguments["archive_id"] as? String ?? "")
            }.value
        }
        guard FileManager.default.isExecutableFile(atPath:AppPaths.runtime.appendingPathComponent(".venv/bin/python").path) else {
            throw BridgeFailure(message:"转写环境尚未配置，请在设置的「转写环境」中检查并修复。历史录音仍可查看。")
        }
        let payload = try JSONSerialization.data(withJSONObject:["action":action,"arguments":arguments])
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos:.userInitiated).async {
                do {
                    let process = Process(); process.executableURL = AppPaths.runtime.appendingPathComponent(".venv/bin/python")
                    process.arguments = [AppPaths.runtime.appendingPathComponent("app_bridge.py").path]
                    process.currentDirectoryURL = AppPaths.runtime
                    var env = ProcessInfo.processInfo.environment; env["MEETING_NATIVE_BROKER"] = "1"; env["PYTHONUNBUFFERED"] = "1"
                    process.environment = env
                    let input = Pipe(), output = Pipe(), error = Pipe()
                    process.standardInput = input; process.standardOutput = output; process.standardError = error
                    try process.run(); input.fileHandleForWriting.write(payload); try? input.fileHandleForWriting.close()
                    let errorBox = DataBox(); let group = DispatchGroup(); group.enter()
                    DispatchQueue.global().async { errorBox.data = error.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                    let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit(); group.wait()
                    guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
                        throw BridgeFailure(message:"本地运行环境没有返回有效结果")
                    }
                    if let message = object["error"] as? String { throw BridgeFailure(message:message) }
                    guard let result = object["result"] else { throw BridgeFailure(message:"本地接口结果为空") }
                    continuation.resume(returning:result)
                } catch { continuation.resume(throwing:error) }
            }
        }
    }
}
private final class DataBox: @unchecked Sendable { var data = Data() }

@MainActor final class NativeBroker: ObservableObject {
    private var timer: Timer?; private var processing = Set<String>()
    var accessReady = false
    func start() {
        guard timer == nil else { return }
        try? FileManager.default.createDirectory(at:AppPaths.inbox,withIntermediateDirectories:true)
        let marker:[String:Any] = ["pid":ProcessInfo.processInfo.processIdentifier,
            "version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown",
            "custom_icon_loaded":AppDelegate.customIconLoaded]
        if let data = try? JSONSerialization.data(withJSONObject:marker) {
            try? data.write(to:AppPaths.runtime.appendingPathComponent(".runtime/native-agent.json"),options:.atomic)
        }
        timer = Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in Task { @MainActor in self?.poll() } }
    }
    private func poll() {
        let files = (try? FileManager.default.contentsOfDirectory(at:AppPaths.inbox,includingPropertiesForKeys:nil)) ?? []
        for file in files where file.lastPathComponent.hasSuffix(".request.json") {
            let id = String(file.lastPathComponent.dropLast(".request.json".count))
            guard id.count == 32, id.allSatisfy({$0.isHexDigit}), !processing.contains(id) else { continue }
            processing.insert(id)
            Task {
                var reply:[String:Any]
                do {
                    guard accessReady else { throw BridgeFailure(message:"请先打开会议记录 App，并授权指定的资料库文件夹。") }
                    let request = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any]
                    let action = request?["action"] as? String ?? ""
                    let allowed = ["meeting_asr_health","list_meeting_recordings","transcribe_meeting_attachment","submit_meeting_transcription","get_transcription_status","get_meeting_transcript","archive_meeting_minutes"]
                    guard allowed.contains(action) else { throw BridgeFailure(message:"不支持的技能调用") }
                    let result = try await Engine.shared.callRaw(action,request?["arguments"] as? [String:Any] ?? [:])
                    reply = ["result":result]
                } catch { reply = ["error":error.localizedDescription] }
                if let data = try? JSONSerialization.data(withJSONObject:reply) {
                    try? data.write(to:AppPaths.inbox.appendingPathComponent(id+".reply.json"),options:.atomic)
                }
                try? FileManager.default.removeItem(at:file); processing.remove(id)
                NotificationCenter.default.post(name:.libraryChanged,object:nil)
            }
        }
    }
}
extension Notification.Name {
    static let libraryChanged = Notification.Name("meetingLibraryChanged")
    static let searchLibrary = Notification.Name("meetingSearchLibrary")
}
