import Foundation
import Darwin

enum PathIdentity {
    // Resolve the existing ancestor with POSIX realpath, then append absent children.
    // Foundation can return different aliases for /tmp when a child does not exist.
    static func resolve(_ url:URL)->URL {
        var existing = url.standardizedFileURL;var tail:[String] = []
        while true {
            if let resolved = realpath(existing.path,nil) {
                let path = String(cString:resolved);free(resolved)
                return tail.reversed().reduce(URL(fileURLWithPath:path)) {$0.appendingPathComponent($1)}
            }
            if existing.path == "/" {return url.standardizedFileURL}
            tail.append(existing.lastPathComponent);existing.deleteLastPathComponent()
        }
    }
}

struct NativeLibrary {
    let library:URL
    let state:URL
    let legacy:URL
    init(library:URL = AppPaths.library,state:URL? = nil,legacy:URL = AppPaths.runtime) {
        self.library = library;self.state = state ?? library.appendingPathComponent(".会议数据");self.legacy = legacy
    }
    static func object(_ url:URL)throws->[String:Any] {
        guard let object = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any] else { throw BridgeFailure(message:"资料索引格式不正确") };return object
    }
    static func write(_ object:[String:Any],to url:URL)throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    func indexDirectory()->URL {
        let current = state.appendingPathComponent("archive-index")
        return FileManager.default.fileExists(atPath:current.path) ? current : legacy.appendingPathComponent(".runtime/archive-index")
    }
    func jobDirectory()->URL {
        let current = state.appendingPathComponent("jobs")
        return FileManager.default.fileExists(atPath:current.path) ? current : legacy.appendingPathComponent("jobs")
    }
    func validID(_ id:String)->Bool { id.count == 32 && id.allSatisfy { "0123456789abcdef".contains($0) } }
    func inside(_ path:String,folder:URL)throws->URL {
        let url = PathIdentity.resolve(URL(fileURLWithPath:path))
        let root = PathIdentity.resolve(folder).path
        guard url.path.hasPrefix(root+"/") else { throw BridgeFailure(message:"资料路径超出所选资料库") };return url
    }
    func archive(_ id:String)throws->[String:Any] {
        guard validID(id) else { throw BridgeFailure(message:"无效的录音标识") }
        let a = try Self.object(indexDirectory().appendingPathComponent(id+".json"))
        guard a["archive_id"] as? String == id,let path = a["archive_dir"] as? String else { throw BridgeFailure(message:"录音归属信息不正确") }
        _ = try inside(path,folder:library.appendingPathComponent("归档"));return a
    }
    func jobs()->[String:[String:Any]] {
        var result:[String:[String:Any]] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at:jobDirectory(),includingPropertiesForKeys:nil)) ?? [] where url.pathExtension == "json" {
            guard let job = try? Self.object(url),let aid = job["archive_id"] as? String else { continue }
            if (job["created_at"] as? Double ?? 0) >= (result[aid]?["created_at"] as? Double ?? 0) { result[aid] = job }
        };return result
    }
    func record(_ a:[String:Any],job:[String:Any])->[String:Any] {
        let name = a["original_name"] as? String ?? "录音"
        let minutes = (a["minutes_files"] as? [String] ?? []).last
        let manual = a["manual_tags"] as? [String] ?? []
        let excluded = Set((a["excluded_tags"] as? [String] ?? []).map { $0.lowercased() })
        var seen = Set<String>()
        let tags = (manual + (a["auto_tags"] as? [String] ?? []).filter { !excluded.contains($0.lowercased()) })
            .filter { seen.insert($0.lowercased()).inserted }
        return ["sha256":a["sha256"] ?? NSNull(),"stored_tags":tags,"category":a["category"] ?? NSNull(),"archive_id":a["archive_id"] ?? "","title":a["title"] ?? URL(fileURLWithPath:name).deletingPathExtension().lastPathComponent,
                "project":a["project_name"] ?? "未分类","created_at":a["created_at"] ?? "","origin":a["origin"] ?? "skill",
                "status":job["status"] ?? a["status"] ?? "original_archived","stage":job["stage"] ?? "等待转写",
                "duration":job["duration_seconds"] ?? 0,"job_id":job["id"] ?? NSNull(),"archive_dir":a["archive_dir"] ?? "",
                "audio_path":a["audio_path"] ?? "","minutes_path":minutes as Any? ?? NSNull(),"summary_source":a["summary_source"] ?? "",
                "speakers":job["speakers"] ?? [],"speaker_names":a["speaker_names"] ?? [:],"error":job["error"] ?? NSNull(),
                "bytes":a["bytes"] ?? 0,"archived_at":a["archived_at"] ?? NSNull()]
    }
    func load()->[String:Any] {
        let all = jobs();var records:[[String:Any]] = []
        for url in (try? FileManager.default.contentsOfDirectory(at:indexDirectory(),includingPropertiesForKeys:nil)) ?? [] where url.pathExtension == "json" {
            if let a = try? archive(url.deletingPathExtension().lastPathComponent),let id = a["archive_id"] as? String { records.append(record(a,job:all[id] ?? [:])) }
        }
        records.sort { ($0["created_at"] as? String ?? "") > ($1["created_at"] as? String ?? "") }
        let categories = library.appendingPathComponent("归档/分类")
        let folders = ((try? FileManager.default.contentsOfDirectory(at:categories,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)) ?? [])
            .filter {
                let values = try? $0.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink == false
            }.map(\.lastPathComponent).sorted()
        return ["records":records,"data_root":library.path,"folders":folders]
    }
    func detail(_ id:String)throws->[String:Any] {
        let a = try archive(id),all = jobs(),job = all[id] ?? [:],r = record(a,job:job)
        let folder = URL(fileURLWithPath:a["archive_dir"] as! String)
        var transcript:Any = NSNull(),minutes = "",structured:Any = NSNull()
        if let output = job["output_dir"] as? String {
            let path = try inside(output,folder:folder).appendingPathComponent("transcript.json")
            if FileManager.default.fileExists(atPath:path.path) { transcript = try Self.object(path) }
        }
        if let file = r["minutes_path"] as? String { minutes = try String(contentsOf:inside(file,folder:folder),encoding:.utf8) }
        if let file = a["structured_summary_path"] as? String {
            let url = try inside(file,folder:folder)
            if FileManager.default.fileExists(atPath:url.path) { structured = try Self.object(url) }
        }
        return ["record":r,"transcript":transcript,"minutes_markdown":minutes,"structured":structured,
                "chapters":a["chapters"] ?? (structured as? [String:Any])?["chapters"] ?? []]
    }
}

enum RuntimeAssets {
    static let modules = ["common.py","archive.py","backend.py","worker.py","mcp_server.py","native_broker.py","app_bridge.py","lm_summary.py","record_lifecycle.py","organization.py","environment_manager.py","environment_smoke.py","model-manifest.json","environment-manifest.json","requirements-lock.txt"]
    static func prepare(runtime:URL = AppPaths.runtime,library:URL = AppPaths.library,resources:URL = AppPaths.resources)throws {
        let fm = FileManager.default
        guard !PathIdentity.resolve(library).path.hasPrefix(PathIdentity.resolve(runtime).path+"/"),library.standardizedFileURL != runtime.standardizedFileURL else {
            throw BridgeFailure(message:"资料库不能放在转写环境目录内")
        }
        guard (try? runtime.appendingPathComponent(".runtime").resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {throw BridgeFailure(message:"运行目录不能是符号链接")}
        let owner = runtime.appendingPathComponent(".runtime/environment-owner.json")
        guard (try? runtime.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {throw BridgeFailure(message:"环境目录不能使用符号链接")}
        if fm.fileExists(atPath:owner.path) {
            guard try NativeLibrary.object(owner)["product"] as? String == "io.github.onepixel04.meetingnotes" else {throw BridgeFailure(message:"环境目录不属于本 App")}
        } else if fm.fileExists(atPath:runtime.path),!(try fm.contentsOfDirectory(atPath:runtime.path)).isEmpty {
            guard fm.fileExists(atPath:runtime.appendingPathComponent("app_bridge.py").path),fm.fileExists(atPath:runtime.appendingPathComponent("model-manifest.json").path) else {throw BridgeFailure(message:"环境目录存在其他内容，无法继续配置")}
        }
        try fm.createDirectory(at:runtime.appendingPathComponent(".runtime"),withIntermediateDirectories:true)
        let operation = runtime.appendingPathComponent(".runtime/environment-operation.json")
        if let marker = try? NativeLibrary.object(operation),let pid = marker["pid"] as? Int,kill(Int32(pid),0) != 0 {
            if let worker = marker["worker_pid"] as? Int,kill(Int32(worker),0) == 0 {} else {try? fm.removeItem(at:operation)}
        }
        let state = library.appendingPathComponent(".会议数据")
        let migrated = state.appendingPathComponent("migration-v2.json")
        let oldConfig = (try? NativeLibrary.object(runtime.appendingPathComponent("storage.json"))) ?? [:]
        if !fm.fileExists(atPath:migrated.path) {
            for (old,new) in [(runtime.appendingPathComponent("jobs"),state.appendingPathComponent("jobs")),(runtime.appendingPathComponent(".runtime/archive-index"),state.appendingPathComponent("archive-index"))] {
                try fm.createDirectory(at:new,withIntermediateDirectories:true)
                guard oldConfig["data_root"] as? String == library.path else {continue}
                for url in (try? fm.contentsOfDirectory(at:old,includingPropertiesForKeys:nil)) ?? [] where url.pathExtension == "json" {
                    let id = url.deletingPathExtension().lastPathComponent
                    guard id.count == 32,id.allSatisfy({"0123456789abcdef".contains($0)}) else { continue }
                    let dest = new.appendingPathComponent(url.lastPathComponent)
                    if !fm.fileExists(atPath:dest.path) { try fm.copyItem(at:url,to:dest) }
                }
            }
            try NativeLibrary.write(["schema":2],to:migrated)
        }
        for name in modules {
            let source = resources.appendingPathComponent(name),target = runtime.appendingPathComponent(name)
            let data = try Data(contentsOf:source)
            if (try? Data(contentsOf:target)) != data { try data.write(to:target,options:.atomic) }
        }
        var config = (try? NativeLibrary.object(runtime.appendingPathComponent("storage.json"))) ?? [:]
        config["data_root"] = library.path;config["state_root"] = state.path;config["native_app"] = Bundle.main.bundleURL.path
        try NativeLibrary.write(config,to:runtime.appendingPathComponent("storage.json"))
        try NativeLibrary.write(["product":"io.github.onepixel04.meetingnotes","schema":1],to:runtime.appendingPathComponent(".runtime/environment-owner.json"))
    }
}
