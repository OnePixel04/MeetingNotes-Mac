import Foundation

struct CommandResult { var status:Int32;var output:String;var error:String }
private final class CommandControl:@unchecked Sendable {
    private let lock = NSLock();private var process:Process?;private var cancelled = false
    func attach(_ p:Process)->Bool { lock.lock();defer {lock.unlock()};process = p;return !cancelled }
    func cancel() { lock.lock();cancelled = true;let p = process;lock.unlock();if p?.isRunning == true { p?.terminate() } }
    var isCancelled:Bool { lock.lock();defer {lock.unlock()};return cancelled }
}
private final class CommandData:@unchecked Sendable { var data = Data() }
enum CommandRunner {
    static func run(_ executable:URL,_ arguments:[String],environment:[String:String] = [:],timeout:TimeInterval = 60,onLine:(@Sendable (String)->Void)? = nil) async throws -> CommandResult {
        let control = CommandControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos:.userInitiated).async {
                    do {
                        let p = Process();p.executableURL = executable;p.arguments = arguments
                        p.environment = ProcessInfo.processInfo.environment.merging(environment,uniquingKeysWith:{$1})
                        let output = Pipe(),error = Pipe();p.standardOutput = output;p.standardError = error;p.standardInput = FileHandle.nullDevice
                        guard control.attach(p) else { throw CancellationError() }
                        try p.run()
                        if control.isCancelled {p.terminate()}
                        let watchdog = DispatchWorkItem { control.cancel() }
                        DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:watchdog)
                        let errors = CommandData(),group = DispatchGroup();group.enter()
                        DispatchQueue.global().async { errors.data = error.fileHandleForReading.readDataToEndOfFile();group.leave() }
                        var data = Data(),pending = Data()
                        while true {
                            let part = output.fileHandleForReading.availableData
                            if part.isEmpty {break}
                            data.append(part);pending.append(part)
                            while let range = pending.firstRange(of:Data([10])) {
                                let line = pending.subdata(in:pending.startIndex..<range.lowerBound)
                                pending.removeSubrange(pending.startIndex..<range.upperBound)
                                if let line = String(data:line,encoding:.utf8) { onLine?(line) }
                            }
                        }
                        p.waitUntilExit();group.wait();watchdog.cancel()
                        if control.isCancelled { throw CancellationError() }
                        continuation.resume(returning:CommandResult(status:p.terminationStatus,output:String(decoding:data,as:UTF8.self),error:String(decoding:errors.data,as:UTF8.self)))
                    } catch { continuation.resume(throwing:error) }
                }
            }
        } onCancel: { control.cancel() }
    }
    static func json(_ output:String)throws->Any {
        let text = output.trimmingCharacters(in:.whitespacesAndNewlines)
        if let data = text.data(using:.utf8),let result = try? JSONSerialization.jsonObject(with:data) { return result }
        for line in text.components(separatedBy:.newlines).reversed() {
            if let data = line.data(using:.utf8),let result = try? JSONSerialization.jsonObject(with:data) { return result }
        }
        if let start = text.firstIndex(where:{$0 == "[" || $0 == "{"}),let data = String(text[start...]).data(using:.utf8) { return try JSONSerialization.jsonObject(with:data) }
        throw BridgeFailure(message:"本地组件未返回有效结果")
    }
}
