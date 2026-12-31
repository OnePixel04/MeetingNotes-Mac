import Foundation
import SwiftUI
import CryptoKit
import Darwin

struct EnvironmentFile:Decodable { var path:String;var bytes:Int64;var sha256:String }
struct EnvironmentManifest:Decodable {
    struct Bootstrap:Decodable {var version:String;var url:String;var sha256:String}
    var version:String;var pythonVersion:String;var uv:Bootstrap;var files:[EnvironmentFile]
    static func load(_ resources:URL)throws->Self {
        let d = JSONDecoder();d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(Self.self,from:Data(contentsOf:resources.appendingPathComponent("environment-manifest.json")))
    }
}
struct EnvironmentCheck:Identifiable,Equatable {
    enum State:String {case ready,repair,manual,warning}
    var id:String;var title:String;var detail:String;var state:State
}
enum EnvironmentFiles {
    static func digest(_ url:URL)throws->String {
        let f = try FileHandle(forReadingFrom:url);defer {try? f.close()};var hash = SHA256()
        while let data = try f.read(upToCount:4*1024*1024),!data.isEmpty { hash.update(data:data) }
        return hash.finalize().map {String(format:"%02x",$0)}.joined()
    }
    static func size(_ url:URL)->Int64 {
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.fileSizeKey]) else {return 0}
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true { return Int64(values.fileSize ?? 0) }
        guard let walker = fm.enumerator(at:url,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[]) else {return 0}
        var total:Int64 = 0
        for case let file as URL in walker {
            if let v = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),v.isRegularFile == true,v.isSymbolicLink != true { total += Int64(v.fileSize ?? 0) }
        };return total
    }
    static func modelProblems(_ root:URL,manifest:EnvironmentManifest,deep:Bool)throws->[String] {
        var failed:[String] = []
        for file in manifest.files {
            try Task.checkCancellation()
            let path = root.appendingPathComponent(file.path)
            let approved = PathIdentity.resolve(root).path+"/"
            let values = try? path.resourceValues(forKeys:[.fileSizeKey,.isSymbolicLinkKey])
            guard PathIdentity.resolve(path).path.hasPrefix(approved),values?.isSymbolicLink != true,Int64(values?.fileSize ?? -1) == file.bytes else {failed.append(file.path);continue}
            if deep,try digest(path) != file.sha256 {failed.append(file.path)}
        };return failed
    }
}

final class MaintenanceLease {
    let runtime:URL;private var fd:Int32 = -1
    init(runtime:URL,library:NativeLibrary)throws {
        self.runtime = runtime
        try FileManager.default.createDirectory(at:runtime.appendingPathComponent(".runtime"),withIntermediateDirectories:true)
        fd = open(runtime.appendingPathComponent(".runtime/queue.lock").path,O_CREAT|O_RDWR,0o600)
        guard fd >= 0,flock(fd,LOCK_EX|LOCK_NB) == 0 else { if fd>=0 {close(fd)};fd = -1;throw BridgeFailure(message:"转写队列正在处理请求，请稍后再维护环境") }
        do {
            let marker = runtime.appendingPathComponent(".runtime/environment-operation.json")
            if let old = try? NativeLibrary.object(marker),let pid = old["pid"] as? Int,kill(Int32(pid),0) == 0 { throw BridgeFailure(message:"另一个环境维护任务正在运行") }
            if let old = try? NativeLibrary.object(marker),let pid = old["worker_pid"] as? Int,kill(Int32(pid),0) == 0 {throw BridgeFailure(message:"已有环境安装进程正在运行，请稍后重试")}
            for url in (try? FileManager.default.contentsOfDirectory(at:library.jobDirectory(),includingPropertiesForKeys:nil)) ?? [] where url.pathExtension == "json" {
                if let j = try? NativeLibrary.object(url),["running","queued"].contains(j["status"] as? String ?? "") { throw BridgeFailure(message:"仍有录音正在转写，请完成后再修复或卸载") }
            }
            try NativeLibrary.write(["pid":ProcessInfo.processInfo.processIdentifier,"product":"io.github.onepixel04.meetingnotes"],to:marker)
            flock(fd,LOCK_UN);close(fd);fd = -1
        } catch {flock(fd,LOCK_UN);close(fd);fd = -1;throw error}
    }
    func finish() { try? FileManager.default.removeItem(at:runtime.appendingPathComponent(".runtime/environment-operation.json")) }
    deinit {if fd>=0 {flock(fd,LOCK_UN);close(fd)}}
    func stopService() async throws {
        let file = runtime.appendingPathComponent(".runtime/server.pid")
        guard let text = try? String(contentsOf:file,encoding:.utf8),let pid = Int32(text.trimmingCharacters(in:.whitespacesAndNewlines)),kill(pid,0) == 0 else {return}
        let ps = try await CommandRunner.run(URL(fileURLWithPath:"/bin/ps"),["-p",String(pid),"-o","args="],timeout:5)
        guard ps.output.contains(runtime.appendingPathComponent("backend.py").path) else {throw BridgeFailure(message:"后台进程归属不明确，已停止维护")}
        kill(pid,SIGTERM)
        for _ in 0..<60 { if kill(pid,0) != 0 {return};try await Task.sleep(for:.milliseconds(100)) }
        throw BridgeFailure(message:"后台服务仍在退出，请稍后再试")
    }
}

enum EnvironmentRemoval {
    static func remove(runtime:URL,library:URL,includeModels:Bool,confirmation:String)throws {
        guard confirmation == "卸载" else {throw BridgeFailure(message:"请输入“卸载”确认本次操作")}
        let root = PathIdentity.resolve(runtime)
        guard (try? runtime.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true,root.path != "/",!PathIdentity.resolve(library).path.hasPrefix(root.path+"/"),root != PathIdentity.resolve(library),
              let owner = try? NativeLibrary.object(root.appendingPathComponent(".runtime/environment-owner.json")),owner["product"] as? String == "io.github.onepixel04.meetingnotes" else {
            throw BridgeFailure(message:"环境目录的归属或资料库位置不正确，已停止卸载")
        }
        let fm = FileManager.default
        let names = [".venv",".python",".tools",".environments",".previous",".cache",".downloads"]+(includeModels ? ["models"] : [])
        for name in names {
            let file = root.appendingPathComponent(name)
            if fm.fileExists(atPath:file.path) || (try? file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == true {try fm.removeItem(at:file)}
        }
        try? fm.removeItem(at:root.appendingPathComponent(".runtime/environment-verified.json"))
    }
}

@MainActor final class EnvironmentManager:ObservableObject {
    @Published var checks:[EnvironmentCheck] = []
    @Published var isBusy = false
    @Published var checking = false
    @Published var phase = "尚未检查环境"
    @Published var progress:Double?
    @Published var detail = ""
    @Published var error:String?
    @Published var checkedAt:Date?
    @Published var modelsBytes:Int64 = 0
    @Published var runtimeBytes:Int64 = 0
    @Published var cacheBytes:Int64 = 0
    @Published var transcriptionReady = false
    private var task:Task<Void,Never>?
    let runtime:URL;let resources:URL
    init(runtime:URL = AppPaths.runtime,resources:URL = AppPaths.resources) {self.runtime = runtime;self.resources = resources}
    var repairNeeded:Bool {checks.contains {$0.state == .repair}}
    var summary:String {
        if isBusy {return phase}
        if transcriptionReady { return repairNeeded ? "转写可用 · 有组件可更新" : "转写环境已就绪" }
        return checks.isEmpty ? "检查后即可配置转写能力" : "转写环境需要配置"
    }
    func cancel() {task?.cancel()}
    func check(deep:Bool = false) {
        guard !isBusy,!checking else {return}
        task = Task {await performCheck(deep:deep)}
    }
    private func networkReady() async->Bool {
        let urls = ["https://modelscope.cn/api/v1/models/Qwen/Qwen3-ASR-1.7B/repo/files?Revision=master","https://api.github.com/repos/astral-sh/uv/releases/tags/0.13.5","https://pypi.org/pypi/mlx-qwen3-asr/json"]
        for address in urls {
            do {
                var request = URLRequest(url:URL(string:address)!);request.timeoutInterval = 8
                let (_,response) = try await URLSession.shared.data(for:request)
                guard let http = response as? HTTPURLResponse,(200..<400).contains(http.statusCode) else {return false}
            } catch {return false}
        };return true
    }
    func performCheck(deep:Bool = false) async {
        checking = true;error = nil;phase = deep ? "正在深度校验模型" : "正在检查环境"
        defer {checking = false;progress = nil}
        var result:[EnvironmentCheck] = []
        #if arch(arm64)
        result.append(.init(id:"hardware",title:"设备与系统",detail:"Apple Silicon · macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)",state:.ready))
        #else
        result.append(.init(id:"hardware",title:"设备与系统",detail:"当前版本需要 Apple Silicon Mac",state:.manual))
        #endif
        let network = await networkReady()
        result.append(.init(id:"network",title:"在线下载源",detail:network ? "运行组件与模型下载源可连接" : "部分下载源暂不可连接；已安装组件仍可使用",state:network ? .ready : .warning))
        do {
            let manifest = try EnvironmentManifest.load(resources)
            let root = runtime
            let bad = try await Task.detached {try EnvironmentFiles.modelProblems(root,manifest:manifest,deep:deep)}.value
            let missing = manifest.files.filter {bad.contains($0.path)}.reduce(Int64(0)) {$0+$1.bytes}
            let parent = runtime.deletingLastPathComponent()
            let free = (try? parent.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
            let enough = free >= missing+1_500_000_000
            result.append(.init(id:"space",title:"可用空间",detail:enough ? "空间充足，按需补下载缺失内容" : "建议至少预留 \(ByteCountFormatter.string(fromByteCount:missing+1_500_000_000,countStyle:.file)) 可用空间",state:enough ? .ready : .manual))
            result.append(.init(id:"models",title:"转写与发言人模型",detail:bad.isEmpty ? (deep ? "全部文件 SHA256 校验通过" : "模型文件齐全 · 约 6.6 GB") : "\(bad.count) 个文件缺失或异常，预计补下载 \(ByteCountFormatter.string(fromByteCount:missing,countStyle:.file))",state:bad.isEmpty ? .ready : .repair))
            let python = runtime.appendingPathComponent(".venv/bin/python")
            var runtimeOK = false,portable = false
            if FileManager.default.isExecutableFile(atPath:python.path) {
                let check = try await CommandRunner.run(python,[resources.appendingPathComponent("environment_manager.py").path,"check","--runtime",runtime.path,"--resources",resources.path],timeout:50)
                if check.status == 0,let obj = try? CommandRunner.json(check.output) as? [String:Any] {
                    runtimeOK = obj["runtime_ok"] as? Bool ?? false;portable = obj["portable"] as? Bool ?? false
                    detail = (obj["errors"] as? [String] ?? []).joined(separator:"；")
                }
            }
            result.append(.init(id:"runtime",title:"转写与音频组件",detail:runtimeOK ? (portable ? "独立运行环境可用，无需 Homebrew" : "旧版环境可用，可一键升级为独立环境") : "缺少组件或环境异常，可在线修复",state:runtimeOK && portable ? .ready : .repair))
            transcriptionReady = runtimeOK && bad.isEmpty
            let paths = [runtime.appendingPathComponent("models"),runtime.appendingPathComponent(".cache"),runtime.appendingPathComponent(".downloads")]
            let sizes = await Task.detached {paths.map(EnvironmentFiles.size)}.value
            modelsBytes = sizes[0];cacheBytes = sizes[1]+sizes[2]
            let envPaths = [".venv",".python",".tools",".environments",".previous"].map {runtime.appendingPathComponent($0)}
            runtimeBytes = await Task.detached {envPaths.reduce(Int64(0)) {$0+EnvironmentFiles.size($1)}}.value
            let authorized = UserDefaults.standard.data(forKey:"libraryBookmark") != nil
            result.append(.init(id:"library",title:"资料库授权",detail:authorized ? "使用已选择的资料库，录音与环境分开保存" : "请选择资料库文件夹并完成系统授权",state:authorized ? .ready : .manual))
            checks = result;checkedAt = Date();phase = summary
        } catch is CancellationError {phase = "已取消检查"}
        catch {self.error = error.localizedDescription;checks = result;phase = "检查未完成"}
    }
    func repair() {
        guard !isBusy,!checking else {return}
        isBusy = true;error = nil;phase = "准备在线修复";progress = nil
        task = Task { [self] in
            defer {isBusy = false;progress = nil}
            var lease:MaintenanceLease?
            do {
                #if !arch(arm64)
                throw BridgeFailure(message:"当前版本需要 Apple Silicon Mac")
                #endif
                guard await networkReady() else {throw BridgeFailure(message:"无法连接环境下载源，请检查网络后重试")}
                guard let libraryCheck = checks.first(where:{$0.id == "library"}),libraryCheck.state == .ready else {throw BridgeFailure(message:"请先在「资料库与存储」中选择资料库")}
                guard checks.first(where:{$0.id == "space"})?.state != .manual else {throw BridgeFailure(message:"可用空间不足，请释放空间后重试")}
                for name in [".runtime",".tools",".python",".environments",".cache",".downloads","models"] {
                    let child = runtime.appendingPathComponent(name)
                    guard (try? child.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {throw BridgeFailure(message:"环境目录含符号链接：\(name)。请使用 App 专属目录后重试")}
                }
                lease = try MaintenanceLease(runtime:runtime,library:NativeLibrary());try await lease!.stopService()
                let manifest = try EnvironmentManifest.load(resources)
                try await prepareUV(manifest)
                phase = "准备独立 Python";detail = "首次准备需要联网下载，已安装部分会复用"
                let env = ["UV_PYTHON_INSTALL_DIR":runtime.appendingPathComponent(".python").path,"UV_PYTHON_BIN_DIR":runtime.appendingPathComponent(".tools").path,"UV_CACHE_DIR":runtime.appendingPathComponent(".cache/uv").path,"UV_NO_CONFIG":"1","UV_PYTHON_PREFERENCE":"only-managed"]
                let uv = runtime.appendingPathComponent(".tools/uv")
                let installed = try await CommandRunner.run(uv,["python","install",manifest.pythonVersion,"--no-bin"],environment:env,timeout:600)
                guard installed.status == 0 else {throw BridgeFailure(message:"独立 Python 下载未完成："+String(installed.error.suffix(800)))}
                let found = try await CommandRunner.run(uv,["python","find",manifest.pythonVersion],environment:env,timeout:30)
                let path = found.output.trimmingCharacters(in:.whitespacesAndNewlines)
                guard found.status == 0,path.hasPrefix(runtime.appendingPathComponent(".python").path+"/") else {throw BridgeFailure(message:"无法定位独立 Python")}
                let interpreter = URL(fileURLWithPath:path)
                let probe = try? await CommandRunner.run(interpreter,["-c","import sys,ssl,venv;print(sys.version_info[:2])"],timeout:8)
                if probe?.status != 0 {
                    phase = "修复独立 Python"
                    let fixed = try await CommandRunner.run(uv,["python","install",manifest.pythonVersion,"--no-bin","--reinstall"],environment:env,timeout:600)
                    guard fixed.status == 0 else {throw BridgeFailure(message:"独立 Python 修复失败，请重试")}
                }
                let args = [resources.appendingPathComponent("environment_manager.py").path,"repair","--runtime",runtime.path,"--resources",resources.path,"--python",path]
                let completed = try await CommandRunner.run(URL(fileURLWithPath:path),args,environment:env,timeout:7200) { [weak self] line in
                    guard let data = line.data(using:.utf8),let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else {return}
                    Task { @MainActor in self?.phase = object["stage"] as? String ?? "正在修复";self?.progress = object["progress"] as? Double;self?.detail = object["detail"] as? String ?? "" }
                }
                guard completed.status == 0 else {throw BridgeFailure(message:"修复未完成，已下载部分可继续复用。"+String(completed.error.suffix(500)))}
                lease?.finish();lease = nil
                await performCheck();phase = transcriptionReady ? "修复完成，转写已就绪" : "修复完成，请查看检查结果"
            } catch is CancellationError {phase = "已取消，下载进度已保留"}
            catch {
                if Task.isCancelled {phase = "已取消，下载进度已保留"}
                else {self.error = error.localizedDescription;phase = "修复未完成，可重试"}
            }
            lease?.finish()
        }
    }
    private func prepareUV(_ manifest:EnvironmentManifest) async throws {
        let fm = FileManager.default,tools = runtime.appendingPathComponent(".tools")
        try fm.createDirectory(at:tools,withIntermediateDirectories:true)
        let executable = tools.appendingPathComponent("uv")
        if fm.isExecutableFile(atPath:executable.path),let version = try? await CommandRunner.run(executable,["--version"],timeout:5),version.status == 0,version.output.split(separator:" ").prefix(2).joined(separator:" ") == "uv "+manifest.uv.version {return}
        phase = "下载安装组件";detail = "仅安装在本 App 的专属目录"
        var request = URLRequest(url:URL(string:manifest.uv.url)!);request.timeoutInterval = 120
        let (temp,response) = try await URLSession.shared.download(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,response.url?.scheme == "https",try EnvironmentFiles.digest(temp) == manifest.uv.sha256 else {throw BridgeFailure(message:"安装组件下载校验未通过，请重试")}
        let archive = tools.appendingPathComponent("uv-bootstrap.tar.gz")
        try? fm.removeItem(at:archive);try fm.moveItem(at:temp,to:archive)
        let unpacked = tools.appendingPathComponent("bootstrap-"+UUID().uuidString);try fm.createDirectory(at:unpacked,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:unpacked);try? fm.removeItem(at:archive)}
        let result = try await CommandRunner.run(URL(fileURLWithPath:"/usr/bin/tar"),["-xzf",archive.path,"-C",unpacked.path],timeout:30)
        guard result.status == 0 else {throw BridgeFailure(message:"安装组件解包失败")}
        let ready = unpacked.appendingPathComponent("uv-aarch64-apple-darwin/uv")
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:ready.path)
        guard rename(ready.path,executable.path) == 0 else {throw BridgeFailure(message:"无法替换安装组件，请检查专属目录权限")}
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
    }
    func uninstall(includeModels:Bool,confirmation:String) async->Bool {
        guard !isBusy,!checking else {return false};isBusy = true;error = nil;phase = "正在卸载专属环境"
        defer {isBusy = false;progress = nil}
        do {
            let lease = try MaintenanceLease(runtime:runtime,library:NativeLibrary());defer {lease.finish()}
            try await lease.stopService()
            let root = runtime,library = AppPaths.library
            try await Task.detached {try EnvironmentRemoval.remove(runtime:root,library:library,includeModels:includeModels,confirmation:confirmation)}.value
            transcriptionReady = false;await performCheck();phase = "环境已卸载，历史资料保留";return true
        } catch {self.error = error.localizedDescription;phase = "卸载未完成，请查看详情";return false}
    }
    func clearCache() async {
        guard !isBusy,!checking else {return};isBusy = true;defer {isBusy = false}
        do {
            let lease = try MaintenanceLease(runtime:runtime,library:NativeLibrary());defer {lease.finish()}
            let owner = try NativeLibrary.object(runtime.appendingPathComponent(".runtime/environment-owner.json"))
            guard owner["product"] as? String == "io.github.onepixel04.meetingnotes" else {throw BridgeFailure(message:"无法确认环境归属")}
            for name in [".cache",".downloads"] {let p = runtime.appendingPathComponent(name);if FileManager.default.fileExists(atPath:p.path) {try FileManager.default.removeItem(at:p)}}
            cacheBytes = 0;phase = "下载缓存已清理"
        } catch {self.error = error.localizedDescription}
    }
}
