import Foundation
import AppKit

// Only configured loopback endpoints and a few documented local defaults are probed.
enum LocalProvider:String,Codable,CaseIterable,Identifiable {
    case automatic = "auto",kapitsa,lmStudio = "lmstudio",ollama,compatible = "openai"
    var id:String {rawValue}
    var label:String {switch self {case .automatic:return "自动检测";case .kapitsa:return "Kapitsa";case .lmStudio:return "LM Studio";case .ollama:return "Ollama";case .compatible:return "其他兼容服务"}}
    var defaultEndpoint:String {switch self {case .kapitsa:return "http://127.0.0.1:8000/v1";case .ollama:return "http://127.0.0.1:11434/v1";case .compatible:return "http://127.0.0.1:8080/v1";default:return "http://127.0.0.1:1234/v1"}}
    var website:URL {URL(string:self == .kapitsa ? "https://github.com/nace-ai/kapitsa" : self == .ollama ? "https://ollama.com/download" : self == .compatible ? "https://github.com/ggml-org/llama.cpp/tree/master/tools/server" : "https://lmstudio.ai/download")!}
}
struct LocalConnection:Codable {
    var endpoint:String;var model:String;var apiKey:String;var automaticEndpoint:Bool
    var autoSelectLoaded:Bool;var autoPrepareModel:Bool;var outputFormat:String
    init(provider:LocalProvider) {endpoint = provider.defaultEndpoint;model = "";apiKey = "";automaticEndpoint = provider != .compatible;autoSelectLoaded = true;autoPrepareModel = true;outputFormat = "auto"}
    init(_ settings:SummarySettings) {endpoint = settings.endpoint;model = settings.model;apiKey = settings.apiKey;automaticEndpoint = settings.automaticEndpoint;autoSelectLoaded = settings.autoSelectLoaded;autoPrepareModel = settings.autoPrepareModel;outputFormat = settings.outputFormat}
}
extension SummarySettings {
    var service:LocalProvider {provider == .automatic ? resolvedProvider : provider}
    func connection(_ kind:LocalProvider)->LocalConnection {kind == service ? LocalConnection(self) : connections[kind.rawValue] ?? LocalConnection(provider:kind)}
    mutating func load(_ p:LocalConnection) {endpoint = p.endpoint;model = p.model;apiKey = p.apiKey;automaticEndpoint = p.automaticEndpoint;autoSelectLoaded = p.autoSelectLoaded;autoPrepareModel = p.autoPrepareModel;outputFormat = p.outputFormat}
    mutating func selectProvider(_ kind:LocalProvider) {
        connections[service.rawValue] = LocalConnection(self)
        provider = kind
        if kind != .automatic {load(connections[kind.rawValue] ?? LocalConnection(provider:kind));resolvedProvider = kind}
    }
    mutating func adopt(_ kind:LocalProvider,endpoint address:String) {
        if kind != service {connections[service.rawValue] = LocalConnection(self);load(connections[kind.rawValue] ?? LocalConnection(provider:kind))}
        resolvedProvider = kind;endpoint = address
    }
}
struct LocalService:Identifiable {var provider:LocalProvider;var endpoint:String;var models:[ModelEntry];var connected = true;var id:String {provider.rawValue+"|"+endpoint}}
struct LocalDiscoveryResult {var selected:LocalService?;var services:[LocalService];var message:String}

enum LocalEndpoint {
    static func normalize(_ address:String)throws->URL {
        guard var c = URLComponents(string:address.trimmingCharacters(in:.whitespacesAndNewlines)),["http","https"].contains(c.scheme ?? ""),["127.0.0.1","localhost","::1","[::1]"].contains(c.host ?? ""),c.user == nil,c.password == nil,c.query == nil,c.fragment == nil else {throw BridgeFailure(message:"请填写本机兼容接口地址，例如 http://127.0.0.1:8000/v1")}
        while c.path.hasSuffix("/") {c.path.removeLast()}
        if c.path.hasSuffix("/chat/completions") {c.path = String(c.path.dropLast(17))}
        else if c.path.hasSuffix("/models") {c.path = String(c.path.dropLast(7))}
        if c.path.isEmpty {c.path = "/v1"}
        guard let url = c.url else {throw BridgeFailure(message:"接口地址格式不正确")};return url
    }
    static func origin(_ address:URL)->URL {var c = URLComponents(url:address,resolvingAgainstBaseURL:false)!;c.path = "";return c.url!}
    static func same(_ lhs:String,_ rhs:String)->Bool {(try? normalize(lhs)) == (try? normalize(rhs)) && (try? normalize(lhs)) != nil}
}
private final class LocalRedirects:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        guard let original = task.originalRequest?.url,let target = request.url,
              (try? LocalEndpoint.normalize(target.absoluteString)) != nil,LocalEndpoint.origin(original) == LocalEndpoint.origin(target) else {completionHandler(nil);return}
        completionHandler(request)
    }
}
enum LocalModelService {
    private static let redirects = LocalRedirects()
    static let session:URLSession = {let c = URLSessionConfiguration.ephemeral;c.connectionProxyDictionary = [:];c.timeoutIntervalForRequest = 2;c.timeoutIntervalForResource = 4;return URLSession(configuration:c,delegate:redirects,delegateQueue:nil)}()
    static func request(_ url:URL,key:String,timeout:Double = 2) async throws->[String:Any] {
        _ = try LocalEndpoint.normalize(url.absoluteString)
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData);req.timeoutInterval = timeout
        if !key.isEmpty {req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")}
        let (data,response) = try await session.data(for:req)
        guard let http = response as? HTTPURLResponse,http.statusCode == 200 else {throw BridgeFailure(message:(response as? HTTPURLResponse)?.statusCode == 401 ? "本地服务要求认证，请检查 API Token" : "接口未返回模型列表，请检查地址与服务状态")}
        guard let value = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw BridgeFailure(message:"模型列表格式不兼容")};return value
    }
    static func parse(_ list:[[String:Any]],provider:LocalProvider,loaded:Set<String> = [])->[ModelEntry] {
        var entries:[String:ModelEntry] = [:]
        for item in list {
            guard let id = item["id"] as? String ?? item["name"] as? String ?? item["model"] as? String,!id.isEmpty else {continue}
            let type = item["type"] as? String ?? ""
            if type == "embedding" || id.lowercased().contains("embed") {continue}
            if item["downloaded"] as? Bool == false,item["active"] as? Bool != true {continue}
            if provider == .ollama,(item["remote_host"] != nil || item["remote_model"] != nil || id.hasSuffix(":cloud") || id.hasSuffix("-cloud")) {continue}
            let active = item["active"] as? Bool ?? loaded.contains(id)
            let known = item["active"] != nil || provider == .ollama
            entries[id] = ModelEntry(id:id,displayName:item["display_name"] as? String ?? id,isLoaded:active,instanceIdentifier:active ? id : nil,loadStateKnown:known,serverContext:active ? item["context_length"] as? Int : nil)
        }
        return entries.values.sorted {if $0.isLoaded != $1.isLoaded {return $0.isLoaded};return $0.label.localizedStandardCompare($1.label) == .orderedAscending}
    }
    static func probe(_ provider:LocalProvider,connection:LocalConnection,automatic:Bool = false) async throws->LocalService {
        let base = try LocalEndpoint.normalize(connection.endpoint)
        if provider == .lmStudio {
            if automatic {_ = try await request(base.appendingPathComponent("models"),key:connection.apiKey)}
            var native = SummarySettings();native.provider = .lmStudio;native.load(connection)
            let found = try await LMDiscovery.discover(native)
            guard found.connected || !automatic && found.installed else {throw BridgeFailure(message:found.message)}
            return .init(provider:provider,endpoint:found.endpoint,models:found.models,connected:found.connected)
        }
        let object = try await request(base.appendingPathComponent("models"),key:connection.apiKey)
        guard let list = object["data"] as? [[String:Any]] else {throw BridgeFailure(message:"该接口不提供兼容的模型列表；可手动填写模型标识后使用")}
        var loaded = Set<String>()
        if provider == .ollama,let ps = try? await request(LocalEndpoint.origin(base).appendingPathComponent("api/ps"),key:connection.apiKey),let items = ps["models"] as? [[String:Any]] {loaded = Set(items.compactMap {$0["name"] as? String ?? $0["model"] as? String})}
        return .init(provider:provider,endpoint:base.absoluteString,models:parse(list,provider:provider,loaded:loaded))
    }
    static func discover(_ settings:SummarySettings) async throws->LocalDiscoveryResult {
        if settings.provider != .automatic {
            do {let selected = try await probe(settings.provider,connection:settings.connection(settings.provider));return .init(selected:selected,services:[selected],message:status(selected))}
            catch is CancellationError {throw CancellationError()}
            catch {return .init(selected:nil,services:[],message:settings.provider.label+" 未连接："+error.localizedDescription)}
        }
        var kinds:[LocalProvider] = [.kapitsa,.lmStudio,.ollama]
        if settings.service == .compatible || settings.connections[LocalProvider.compatible.rawValue] != nil {kinds.append(.compatible)}
        let found = await withTaskGroup(of:LocalService?.self,returning:[LocalService].self) {group in
            for kind in kinds {let connection = settings.connection(kind);group.addTask {try? await probe(kind,connection:connection,automatic:true)}}
            var result:[LocalService] = [];for await service in group {if let service {result.append(service)}};return result
        }
        try Task.checkCancellation()
        let services = found.sorted {$0.provider.rawValue < $1.provider.rawValue}
        let selected = selectService(services,settings:settings)
        return .init(selected:selected,services:services,message:selected.map(status) ?? "未检测到已启动的本地服务。选择服务类型后可设置地址，或打开模型管理器。")
    }
    static func selectService(_ services:[LocalService],settings:SummarySettings)->LocalService? {
        let previous = services.first {LocalEndpoint.same($0.endpoint,settings.endpoint)}
        if settings.autoSelectLoaded {
            if let previous,previous.models.contains(where:{$0.isLoaded}) {return previous}
            if let active = services.first(where:{$0.models.contains(where:{$0.isLoaded})}) {return active}
        }
        if let previous,!previous.models.isEmpty {return previous}
        return services.first(where:{!$0.models.isEmpty}) ?? services.first
    }
    static func status(_ service:LocalService)->String {
        let known = service.models.filter(\.loadStateKnown)
        if !service.connected {return service.provider.label+" 服务未连接 · \(service.models.count) 个已下载模型"}
        return service.provider.label+" 已连接 · \(service.models.count) 个可用模型"+(known.isEmpty ? "" : " · \(service.models.filter(\.isLoaded).count) 个已加载")
    }
    static func choose(_ models:[ModelEntry],previous:String,preferLoaded:Bool)->ModelEntry? {
        if !preferLoaded,!previous.isEmpty {return models.first(where:{$0.id == previous || $0.instanceIdentifier == previous})}
        if preferLoaded,let active = LMDiscovery.automaticChoice(models,previous:previous) {return active}
        if let existing = models.first(where:{$0.id == previous || $0.instanceIdentifier == previous}) {return existing}
        return models.count == 1 ? models[0] : nil
    }
    @MainActor static func openManager(_ settings:SummarySettings) async throws {
        if settings.service == .lmStudio {try await LMDiscovery.start(settings);return}
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = settings.service == .kapitsa ? [home+"/Applications/Kapitsa Launcher 中文版.app","/Applications/Kapitsa Launcher.app",home+"/Applications/Kapitsa Launcher.app","/Applications/Nearloop.app"] : settings.service == .ollama ? ["/Applications/Ollama.app",home+"/Applications/Ollama.app"] : []
        guard let path = paths.first(where:{FileManager.default.fileExists(atPath:$0)}) else {throw BridgeFailure(message:"请在所用模型工具中启动本地兼容接口，然后返回检测。")}
        _ = try await NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:path),configuration:NSWorkspace.OpenConfiguration())
    }
}
