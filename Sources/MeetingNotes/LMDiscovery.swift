import Foundation
import AppKit

struct LMDiscoveryResult {var models:[ModelEntry];var connected:Bool;var installed:Bool;var endpoint:String;var message:String}
enum LMDiscovery {
    static var cli:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio/bin/lms")}
    static var installed:Bool {FileManager.default.fileExists(atPath:"/Applications/LM Studio.app") || FileManager.default.isExecutableFile(atPath:cli.path)}
    static func base(_ endpoint:String)throws->URL {
        guard var c = URLComponents(string:endpoint),["http","https"].contains(c.scheme ?? ""),["127.0.0.1","localhost","::1","[::1]"].contains(c.host ?? ""),c.user == nil,c.password == nil else {throw BridgeFailure(message:"仅支持本机模型服务地址")}
        c.path = "";c.query = nil;c.fragment = nil;return c.url!
    }
    static func parse(catalog:[[String:Any]],loaded:[[String:Any]])->[ModelEntry] {
        var entries:[String:ModelEntry] = [:]
        for item in catalog where ["llm","vlm"].contains(item["type"] as? String ?? "") {
            guard let key = item["modelKey"] as? String ?? item["key"] as? String ?? item["id"] as? String else {continue}
            let instances = item["loaded_instances"] as? [[String:Any]] ?? []
            let active = loaded.first {($0["modelKey"] as? String ?? $0["key"] as? String ?? $0["id"] as? String) == key}
            let isLoaded = active != nil || !instances.isEmpty || item["state"] as? String == "loaded"
            let identifier = active?["identifier"] as? String ?? instances.first?["id"] as? String ?? (isLoaded ? key : nil)
            entries[key] = ModelEntry(id:key,displayName:item["displayName"] as? String ?? item["display_name"] as? String ?? key,isLoaded:isLoaded,instanceIdentifier:identifier)
        }
        for item in loaded where ["llm","vlm"].contains(item["type"] as? String ?? "") {
            guard let key = item["modelKey"] as? String ?? item["key"] as? String ?? item["id"] as? String else {continue}
            if entries[key] == nil {entries[key] = ModelEntry(id:key,displayName:item["displayName"] as? String ?? key,isLoaded:true,instanceIdentifier:item["identifier"] as? String ?? key)}
        }
        return entries.values.sorted {if $0.isLoaded != $1.isLoaded {return $0.isLoaded};return $0.label.localizedStandardCompare($1.label) == .orderedAscending}
    }
    static func automaticChoice(_ models:[ModelEntry],previous:String)->ModelEntry? {
        let loaded = models.filter(\.isLoaded)
        if let prior = loaded.first(where:{$0.id == previous || $0.instanceIdentifier == previous}) {return prior}
        return loaded.count == 1 ? loaded[0] : nil
    }
    static func request(_ address:URL,key:String) async throws->Any {
        return try await LocalModelService.request(address,key:key,timeout:3)
    }
    static func discover(_ settings:SummarySettings) async throws->LMDiscoveryResult {
        var endpoint = settings.endpoint
        _ = try base(endpoint)
        if settings.automaticEndpoint,FileManager.default.isExecutableFile(atPath:cli.path),let result = try? await CommandRunner.run(cli,["server","status","--json","--quiet"],timeout:4),let status = try? CommandRunner.json(result.output) as? [String:Any],status["running"] as? Bool == true,let port = status["port"] as? Int {endpoint = "http://127.0.0.1:\(port)/v1"}
        let root = try base(endpoint)
        var catalog:[[String:Any]] = [],loaded:[[String:Any]] = [];var connected = false
        for route in ["api/v1/models","api/v0/models"] {
            if let obj = try? await request(root.appendingPathComponent(route),key:settings.apiKey) as? [String:Any],let list = obj["models"] as? [[String:Any]] ?? obj["data"] as? [[String:Any]] {catalog = list;connected = true;break}
        }
        // CLI supplies the precise model key and custom instance identifiers.
        if FileManager.default.isExecutableFile(atPath:cli.path) {
            if let result = try? await CommandRunner.run(cli,["ls","--llm","--json"],timeout:5),result.status == 0,let list = try? CommandRunner.json(result.output) as? [[String:Any]],!list.isEmpty {
                let state = parse(catalog:catalog,loaded:[]).filter(\.isLoaded).map {["type":"llm","modelKey":$0.id,"identifier":$0.instanceIdentifier ?? $0.id]}
                catalog = list;loaded = state
            }
            if let result = try? await CommandRunner.run(cli,["ps","--json"],timeout:5),result.status == 0,let list = try? CommandRunner.json(result.output) as? [[String:Any]] {loaded = list}
        }
        let models = parse(catalog:catalog,loaded:loaded)
        return .init(models:models,connected:connected,installed:installed,endpoint:endpoint,message:connected ? "服务已连接 · \(models.count) 个对话模型 · \(models.filter(\.isLoaded).count) 个已加载" : (installed ? "已安装 LM Studio · 本地 API 服务尚未连接" : "尚未找到 LM Studio"))
    }
    @MainActor static func start(_ settings:SummarySettings) async throws {
        guard installed else {throw BridgeFailure(message:"请先安装 LM Studio，并下载一个对话模型")}
        let app = URL(fileURLWithPath:"/Applications/LM Studio.app")
        if FileManager.default.fileExists(atPath:app.path) {_ = try await NSWorkspace.shared.openApplication(at:app,configuration:NSWorkspace.OpenConfiguration())}
        guard FileManager.default.isExecutableFile(atPath:cli.path) else {throw BridgeFailure(message:"请在 LM Studio 中开启 Developer Server；未找到 lms 命令")}
        let port = try base(settings.endpoint).port ?? 1234
        let result = try await CommandRunner.run(cli,["server","start","--port",String(port),"--bind","127.0.0.1"],timeout:45)
        guard result.status == 0 else {throw BridgeFailure(message:"LM Studio 服务未启动，请在 LM Studio 的 Developer 页面检查")}
    }
}
