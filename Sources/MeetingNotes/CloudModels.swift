import SwiftUI
import Security
import CryptoKit

enum CloudService:String,Codable,CaseIterable {
    case deepseek,qwen,minimax,custom
    var label:String {
        switch self {
        case .deepseek:return "DeepSeek"
        case .qwen:return "通义千问 · 百炼"
        case .minimax:return "MiniMax"
        case .custom:return "自定义 · OpenAI 兼容"
        }
    }
    var presets:[String] {
        switch self {
        case .deepseek:return ["deepseek-flash","deepseek-v4-pro"]
        case .qwen:return ["qwen-plus","qwen-flash","qwen3-max","qwen3.5-plus","qwen3.5-flash"]
        case .minimax:return ["MiniMax-M4","MiniMax-M4-Highspeed","MiniMax-M3.1-Flash","MiniMax-M3"]
        case .custom:return []
        }
    }
}
struct SummaryRoute:Equatable {
    let service:CloudService
    let model:String
    let base:String
    static let local = SummaryRoute(service:.custom,model:"",base:"local")
    var display:String {
        if self == .local {return "本地"}
        return ["deepseek-flash":"Flash","deepseek-v4-pro":"V4 Pro"][model] ?? model
    }
    func validate() throws {
        guard model.range(of:"^[A-Za-z0-9_./:@+-]{1,160}$",options:.regularExpression) != nil,
              base.range(of:"^https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?(/[a-zA-Z0-9._~-]+)*$",options:.regularExpression) != nil,
              let url=URL(string:base),let host=url.host,host.contains("."),!host.hasSuffix(".local"),
              host.last?.isLetter == true,!base.contains("/.."),url.port.map({(1...65535).contains($0)}) ?? true
        else {throw BridgeFailure(message:"请检查模型标识和 HTTPS 服务根地址。")}
    }
    static func sourceLabel(_ value:String)->String {
        let parts=value.split(separator:":",maxSplits:2)
        if parts.count==3,parts[0]=="online",let provider=CloudService(rawValue:String(parts[1])) {
            return provider.label+" · "+String(parts[2])
        }
        return value.hasPrefix("local:") || value.hasPrefix("lmstudio") ? "本地 AI 纪要" : "已归档纪要"
    }
}
enum CloudPolicy:String,Codable,CaseIterable {
    case local = "仅本地", ask = "每次确认", allow = "允许在线"
}
// Keep cloud consent on this device, separate from imported library settings.
struct CloudPreferences:Codable,Equatable {
    var online = false
    var confirm = true
    var mask = true
    var cents = 100
    var policies:[String:CloudPolicy] = [:]
    // Decode 3.0 choices without retaining its depth-dependent routing.
    var model:String?
    var selected:CloudService?
    var selections:[String:String]?
    var catalogs:[String:[String]]?
    var customURL:String?
    var workspace:String?
    var service:CloudService {
        get {selected ?? .deepseek}
        set {selected=newValue}
    }
    func base(_ s:CloudService)->String {
        switch s {
        case .deepseek:return "https://api.deepseek.com"
        case .qwen:
            let id=workspace ?? ""
            return id.isEmpty ? "https://dashscope.aliyuncs.com/compatible-mode/v1" : "https://"+id+".cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        case .minimax:return "https://api.minimax.cn/v1"
        case .custom:return (customURL ?? "").trimmingCharacters(in:CharacterSet(charactersIn:"/ "))
        }
    }
    func scope(_ s:CloudService)->String {s.rawValue+"|"+base(s)}
    func models(_ s:CloudService)->[String] {
        var list=s.presets
        if s != .deepseek {
            for id in catalogs?[scope(s)] ?? [] where !list.contains(id) {list.append(id)}
        }
        let current=choice(s)
        if !current.isEmpty && !list.contains(current){list.append(current)}
        return list
    }
    func choice(_ s:CloudService)->String {
        selections?[scope(s)] ?? (s == .deepseek && model == "pro" ? "deepseek-v4-pro" : s.presets.first ?? "")
    }
    var chosen:String {
        get {choice(service)}
        set {var all=selections ?? [:];all[scope(service)]=newValue;selections=all}
    }
    func makeRoute(_ s:CloudService,_ id:String)->SummaryRoute {
        SummaryRoute(service:s,model:id,base:base(s))
    }
    var route:SummaryRoute { online ? makeRoute(service,chosen) : .local }

    func policy(_ folder:String)->CloudPolicy {
        policies[folder] ?? (folder == "个人生活" ? .local : .ask)
    }
    static var key:String {
        "deepseek.v1." + Data(SHA256.hash(data:Data(AppPaths.library.standardizedFileURL.path.utf8))).base64EncodedString()
    }
    static func read()->Self {
        guard let data = UserDefaults.standard.data(forKey:key),let value = try? JSONDecoder().decode(Self.self,from:data) else {return Self()}
        return value
    }
    func save(){UserDefaults.standard.set(try? JSONEncoder().encode(self),forKey:Self.key)}
}

struct CloudKey {
    let route:SummaryRoute
    private var query:[String:Any] {
        let account=route.service == .deepseek ? "api.deepseek.com" : route.service.rawValue+"."+Data(SHA256.hash(data:Data(route.base.utf8))).base64EncodedString()
        return [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"io.github.onepixel04.meetingnotes.keys",kSecAttrAccount as String:account]
    }
    func read() throws -> String {
        var q=query
        q[kSecReturnData as String]=true
        var item:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&item)
        guard status == errSecSuccess,let data=item as? Data,let value=String(data:data,encoding:.utf8),!value.isEmpty else {
            throw BridgeFailure(message:status == errSecItemNotFound ? "请先在设置 → AI 纪要中保存对应服务的 API Key。" : "无法读取钥匙串，请检查访问权限。")
        }
        return value
    }
    func store(_ value:String?) throws {
        let status:OSStatus
        if let value {
            let token=value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard token.count>8,token.utf8.allSatisfy({$0>32 && $0<127}) else { throw BridgeFailure(message:"请检查 API Key 格式。") }
            let fields:[String:Any]=[kSecValueData as String:Data(token.utf8),kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            let result=SecItemUpdate(query as CFDictionary,fields as CFDictionary)
            status = result == errSecItemNotFound ? SecItemAdd(query.merging(fields){_,v in v} as CFDictionary,nil) : result
        } else {
            status=SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound {return}
        }
        if status != errSecSuccess {throw BridgeFailure(message:"钥匙串操作失败（\(status)）。")}
    }
}
private final class NoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){completionHandler(nil)}
}
enum CloudAccount {
    static func check(_ route:SummaryRoute,balance:Bool) async throws -> (String,[String]) {
        try route.validate()
        guard let url=URL(string:route.base+(balance ? "/user/balance" : "/models")) else {throw BridgeFailure(message:"地址无效")}
        var request=URLRequest(url:url,timeoutInterval:15)
        request.setValue("Bearer "+(try CloudKey(route:route).read()),forHTTPHeaderField:"Authorization")
        let session=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        let (data,response)=try await session.data(for:request)
        let code=(response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw BridgeFailure(message:code == 401 ? "密钥无效，请重新保存。" : "模型列表查询失败，可手动填写模型 ID（\(code)）。")
        }
        if balance,let rows=obj["balance_infos"] as? [[String:Any]] {
            let amounts=rows.compactMap { row -> String? in
                guard let currency=row["currency"] as? String,let amount=row["total_balance"] as? String else {return nil}
                return currency+" "+amount
            }
            if !amounts.isEmpty {return ("可用余额  "+amounts.joined(separator:" · "),[])}
        } else if !balance,let models=obj["data"] as? [[String:Any]],!models.isEmpty {
            let ids=models.compactMap{$0["id"] as? String}.filter{ id in
                id.range(of:"^[A-Za-z0-9_./:@+-]{1,160}$",options:.regularExpression) != nil &&
                (route.service != .qwen || id.lowercased().hasPrefix("qwen")) &&
                (route.service != .minimax || id.lowercased().hasPrefix("minimax"))
            }
            return ("已连接 · 返回 "+String(ids.count)+" 个候选模型，具体权限以调用为准。",Array(Set(ids)).sorted())
        }
        throw BridgeFailure(message:"服务返回内容不完整。")
    }
    static func monthly()->Double {
        let month=Calendar(identifier:.gregorian).dateComponents([.year,.month],from:Date())
        let prefix=String(format:"%04d-%02d",month.year!,month.month!)
        let file=AppPaths.runtime.appendingPathComponent(".runtime/deepseek-usage.tsv")
        let rows=(try? String(contentsOf:file,encoding:.utf8)) ?? ""
        return rows.split(separator:"\n").reduce(0.0){ total,row in
            let f=row.split(separator:"\t")
            return f.count == 5 && f[0] == prefix ? total+(Double(f[4]) ?? 0)/1e6 : total
        }
    }
}
struct CloudSettings:View {
    private var service:CloudService {store.cloud.service}
    private var route:SummaryRoute {store.cloud.makeRoute(service,store.cloud.chosen.isEmpty ? "probe" : store.cloud.chosen)}
    @EnvironmentObject var store:LibraryStore
    @State private var secret=""
    @State private var message="密钥保存在本机钥匙串。刷新模型可测试连接，不发送逐字稿。"
    @State private var working=false
    @State private var cost=0.0
    @State private var deleting=false
    var body:some View {
        Section("在线模型") {
            Picker("服务商",selection:$store.cloud.service) {
                ForEach(CloudService.allCases,id:\.self){Text($0.label).tag($0)}
            }
            if service == .custom {
                TextField("HTTPS 根地址",text:Binding(get:{store.cloud.customURL ?? ""},set:{store.cloud.customURL=$0}),prompt:Text("https://example.com/v1"))
            } else if service == .qwen {
                TextField("北京工作空间 ID",text:Binding(get:{store.cloud.workspace ?? ""},set:{store.cloud.workspace=$0.lowercased().filter{$0.isASCII && ($0.isLetter || $0.isNumber || $0=="-")}}),prompt:Text("留空使用北京公共地址"))
            }
            Picker("模型",selection:$store.cloud.chosen) {
                if store.cloud.chosen.isEmpty {Text("请选择模型").tag("")}
                ForEach(store.cloud.models(service),id:\.self){Text($0).tag($0)}
            }
            if service != .deepseek {
                TextField("指定模型 ID",text:$store.cloud.chosen,prompt:Text("也可手动填写"))
            }
            Text("快速、详细、深度只调整内容和支持的思考参数。切换深度不会更换模型。").font(.caption).foregroundStyle(.secondary)
            SecureField("API Key",text:$secret,prompt:Text("输入新密钥以替换已保存的密钥"))
            HStack {
                Button("保存密钥"){save(secret)}.disabled(secret.isEmpty)
                Button("刷新模型"){check(false)}.disabled(!secret.isEmpty)
                if service == .deepseek {Button("查询余额"){check(true)}.disabled(!secret.isEmpty)}
                if working {ProgressView().controlSize(.small)}
                Spacer()
                Button("移除密钥",role:.destructive){deleting=true}
            }.disabled(working)
            .confirmationDialog("从本机钥匙串移除此服务密钥？",isPresented:$deleting){Button("移除",role:.destructive){save(nil)}}
            Text(message).font(.callout).textSelection(.enabled)
            if service == .deepseek {Link("管理 DeepSeek API Key",destination:URL(string:"https://platform.deepseek.com/api_keys")!)}
            Toggle("App 转写完成后自动生成纪要",isOn:$store.settings.autoSummarize)
        }
        .onChange(of:store.cloud.scope(service)){_,_ in secret="";message="请为当前服务单独保存密钥。"}
        Section("联网与隐私") {
            if service == .deepseek {Toggle("每次发送前确认",isOn:$store.cloud.confirm)}
            Toggle("隐藏发言人和常见个人信息",isOn:$store.cloud.mask)
            Text("只发送逐字稿、时间标记、生成要求和复核草稿。录音和标签库留在本机。隐藏规则覆盖已登记姓名、常见手机号、身份证号和邮箱，仍可能含敏感内容。").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("文件夹联网权限") {
                ForEach(store.folders,id:\.self) { folder in
                    Picker(folder,selection:Binding(get:{store.cloud.policy(folder)},set:{store.cloud.policies[folder]=$0})) {
                        ForEach(CloudPolicy.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                }
            }
            Text(service == .deepseek ? "仅本地优先。只有关闭每次确认且文件夹允许在线时，才能自动发送。按来源归档的录音始终确认。" : "仅本地文件夹不发送。其他文件夹每次发送前均会询问。").font(.caption).foregroundStyle(.secondary)
        }
        if service == .deepseek { Section("DeepSeek 用量与预算") {
            Picker("每份纪要预算",selection:$store.cloud.cents) {
                ForEach([10,50,100,200,500,1000,2000],id:\.self){ Text(String(format:"¥%.2f",Double($0)/100)).tag($0) }
            }
            LabeledContent("本机本月估算",value:String(format:"¥%.4f",cost))
            Text("按高峰未命中单价估算，包含分段和复核。余额不足以外，预计超预算也会停止后续请求。未收到用量的请求不计入，以官方账单为准。").font(.caption).foregroundStyle(.secondary)
            Link("查看官方价格",destination:URL(string:"https://api-docs.deepseek.com/zh-cn/quick_start/pricing/")!)
        }.onAppear{cost=CloudAccount.monthly()}.onChange(of:store.summarizing){_,_ in cost=CloudAccount.monthly()}
        } else {
            Text("该服务按供应商账单计费，不套用 DeepSeek 预算。发送前始终确认。").font(.caption)
        }
    }
    private func save(_ value:String?){
        do {try route.validate();try CloudKey(route:route).store(value);secret="";message=value == nil ? "已移除密钥" : "已保存至钥匙串，可测试连接。"}
        catch {message=error.localizedDescription}
    }
    private func check(_ balance:Bool){
        let target=route
        working=true
        Task {
            defer {working=false}
            do {
                let (status,models)=try await CloudAccount.check(target,balance:balance)
                guard target.base==route.base,target.service==route.service else {return}
                message=status
                if !models.isEmpty {
                    var lists=store.cloud.catalogs ?? [:];lists[store.cloud.scope(target.service)]=models;store.cloud.catalogs=lists
                }
            }
            catch {message=error.localizedDescription}
        }
    }
}
