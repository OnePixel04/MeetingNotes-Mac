import Foundation

struct LibraryPayload: Decodable { var records: [MeetingRecord]; var dataRoot: String; var folders: [String]? }
struct DeletionRequest:Identifiable {
    var records:[MeetingRecord]
    var id:String { records.map(\.id).sorted().joined(separator:"-") }
}
struct BatchDeletionResult:Decodable {
    var deletedIds:[String];var failed:[RecordDeletionFailure]
}
struct RecordDeletionFailure:Decodable { var archiveId:String;var error:String }
struct MeetingRecord: Decodable, Identifiable, Hashable {
    var archiveId: String; var title: String; var project: String; var createdAt: String
    var origin: String; var status: String; var stage: String; var duration: Double
    var jobId: String?; var archiveDir: String; var audioPath: String; var minutesPath: String?
    var summarySource: String; var speakers: [String]; var speakerNames: [String:String]
    var error: String?; var bytes: Int
    var archivedAt: String?
    var category: String?
    var sha256:String?
    var storedTags: [String]?
    var filingFolder: String? {
        if let category { return category.isEmpty ? nil : category }
        return project.isEmpty ? "未分类" : project
    }
    var folderName: String { filingFolder ?? ("来源 · " + sourceLabel) }
    var tags: [String] { storedTags ?? [] }
    var id: String { archiveId }
    var isBusy: Bool { status == "queued" || status == "running" }
    var hasTranscript: Bool { status == "completed" }
    var hasSummary: Bool { minutesPath != nil }
    var isArchived: Bool { archivedAt != nil }
    var sourceLabel: String {
        switch origin {
        case "app": return "本机导入"
        case "codex": return "Codex"
        case "qoder": return "Qoder"
        default: return "其他技能"
        }
    }
    var dateLabel: String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let date = f.date(from: createdAt) ?? ISO8601DateFormatter().date(from: createdAt) ?? Date()
        let d = DateFormatter(); d.locale = Locale(identifier:"zh_CN"); d.dateFormat = "M月d日 HH:mm"
        return d.string(from:date)
    }
}
struct MeetingDetail: Decodable, Equatable {
    var record: MeetingRecord; var transcript: Transcript?; var minutesMarkdown: String
    var structured: SummaryDocument?
    var chapters:[Chapter]
}
struct Transcript: Decodable, Equatable {
    var text: String; var durationSeconds: Double; var processingSeconds: Double
    var speakerSegments: [SpeechSegment]; var speakers: [String]; var warnings: [String]
    var truncated: Bool
    var wordSegments: [AlignedWord]?
}
struct AlignedWord: Decodable, Equatable {
    var paragraph:Int? = nil
    var start: Double; var end: Double; var text: String
}
struct SpeechSegment: Decodable, Identifiable, Equatable {
    var start: Double; var end: Double; var text: String; var speaker: String; var needsReview: Bool
    var id: String { "\(start)-\(end)-\(speaker)" }
}
enum NoteScene:String,CaseIterable,Codable {
    case auto = "智能识别"
    case work = "工作会议"
    case life = "日常生活"
    case idea = "灵感随记"
    case study = "学习笔记"
    case video = "视频总结"
    case interview = "访谈播客"
    case consult = "咨询记录"
    case diary = "个人日记"
    var headings:(overview:String,topics:String,decisions:String,actions:String,questions:String) {
        switch self {
        case .auto: return ("内容摘要","主要内容","明确决定","待办事项","待确认事项")
        case .work: return ("内容总结", "会议议题", "明确决定", "待办事项", "待确认事项")
        case .life: return ("生活摘要", "生活细节", "已定安排", "后续安排", "待确认")
        case .idea: return ("核心想法", "思路与细节", "已定方向", "下一步", "待探索")
        case .study: return ("学习概览", "知识要点", "已定计划", "学习安排", "待弄清的问题")
        case .video: return ("视频概览", "内容要点", "已定安排", "后续安排", "待确认")
        case .interview: return ("访谈概览", "观点与对话", "达成的约定", "后续安排", "开放问题")
        case .consult: return ("咨询摘要", "问题与答复", "已定方案", "后续安排", "待确认")
        case .diary: return ("今日片段", "经历与感受", "我的决定", "提醒", "待确认")
        }
    }
}
struct SummaryDocument: Decodable, Equatable {
    var scene:String?
    var sceneSelection:String?
    var kind:NoteScene { NoteScene(rawValue:scene ?? "") ?? .auto }
    var infoRows:[(String,String)] {
        [("时间",info.time),("地点",info.location),("参与者",info.participants.joined(separator:"、"))].filter { !["","未明确","未知","未提及","无"].contains($0.1.trimmingCharacters(in:.whitespacesAndNewlines)) }
    }
    var summaryMode:String?
    var title: String; var overview: String; var info: MeetingInfo
    var topics: [Topic]; var decisions: [Decision]; var actions: [ActionItem]
    var questions: [String]; var chapters: [Chapter]; var keywords: [String]
}
struct MeetingInfo: Decodable, Equatable { var time: String; var location: String; var participants: [String] }
struct Topic: Decodable, Equatable { var title: String?; var summary: String?; var text: String? }
struct Decision: Decodable, Equatable { var text: String?; var title: String?; var summary: String? }
struct ActionItem: Decodable, Equatable { var task: String?; var owner: String?; var due: String? }
struct Chapter: Decodable, Identifiable, Equatable { var start: Double; var title: String; var summary: String; var id: Double { start } }
struct JobResult: Decodable { var id: String; var status: String; var archiveId: String?; var archiveDir: String?; var stage: String? }
struct ModelEntry: Decodable, Identifiable {
    var id: String; var displayName:String?
    var isLoaded = false;var instanceIdentifier:String?
    var loadStateKnown = true
    var serverContext:Int?
    var availabilityLabel:String {isLoaded ? "已加载" : loadStateKnown ? "已下载" : "服务提供"}
    var label:String { displayName ?? id }
}
struct ModelPayload: Decodable { var models: [ModelEntry]; var source:String? }
enum SummaryMode:String,Codable,CaseIterable {
    case quick,detailed,deep
    var label:String {
        switch self {case .quick:return "快速";case .detailed:return "详细";case .deep:return "深度"}
    }
    var hint:String {
        switch self {
        case .quick:return "关闭思考，提炼核心议题、结论与行动。"
        case .detailed:return "低强度思考，保留讨论依据、过程、例外和待确认事项。"
        case .deep:return "高强度思考，进一步核对分歧、方案变化和依赖，耗时更长。"
        }
    }
}
struct SummarySettings: Codable {
    var summaryScene = NoteScene.auto
    var summaryMode = SummaryMode.detailed
    var endpoint = "http://127.0.0.1:1234/v1"
    var model = "qwen/qwen3.5-9b"
    var temperature = 0.2
    var maxTokens = 4096
    var apiKey = ""
    var autoSummarize = true
    var autoPrepareModel = true
    var contextLength = 32768
    var autoSelectLoaded = true
    var automaticEndpoint = true
    var provider = LocalProvider.automatic
    var resolvedProvider = LocalProvider.lmStudio
    var connections:[String:LocalConnection] = [:]
    var outputFormat = "auto"
    init() {}
    enum CodingKeys:String,CodingKey { case endpoint,model,temperature,maxTokens,apiKey,autoSummarize,autoPrepareModel,contextLength,autoSelectLoaded,automaticEndpoint,provider,resolvedProvider,connections,outputFormat,summaryMode,summaryScene }
    init(from decoder:Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        endpoint = try c.decodeIfPresent(String.self,forKey:.endpoint) ?? endpoint
        model = try c.decodeIfPresent(String.self,forKey:.model) ?? model
        temperature = try c.decodeIfPresent(Double.self,forKey:.temperature) ?? temperature
        maxTokens = try c.decodeIfPresent(Int.self,forKey:.maxTokens) ?? maxTokens
        apiKey = try c.decodeIfPresent(String.self,forKey:.apiKey) ?? apiKey
        autoSummarize = try c.decodeIfPresent(Bool.self,forKey:.autoSummarize) ?? autoSummarize
        autoPrepareModel = try c.decodeIfPresent(Bool.self,forKey:.autoPrepareModel) ?? autoPrepareModel
        autoSelectLoaded = try c.decodeIfPresent(Bool.self,forKey:.autoSelectLoaded) ?? autoSelectLoaded
        automaticEndpoint = try c.decodeIfPresent(Bool.self,forKey:.automaticEndpoint) ?? automaticEndpoint
        provider = try c.decodeIfPresent(LocalProvider.self,forKey:.provider) ?? .automatic
        resolvedProvider = try c.decodeIfPresent(LocalProvider.self,forKey:.resolvedProvider) ?? (URLComponents(string:endpoint)?.port == 8000 ? .kapitsa : URLComponents(string:endpoint)?.port == 11434 ? .ollama : URLComponents(string:endpoint)?.port == 1234 ? .lmStudio : .compatible)
        connections = try c.decodeIfPresent([String:LocalConnection].self,forKey:.connections) ?? [:]
        summaryScene = (try? c.decode(NoteScene.self,forKey:.summaryScene)) ?? .auto
        summaryMode = (try? c.decode(SummaryMode.self,forKey:.summaryMode)) ?? .detailed
        outputFormat = try c.decodeIfPresent(String.self,forKey:.outputFormat) ?? "auto"
        contextLength = try c.decodeIfPresent(Int.self,forKey:.contextLength) ?? contextLength
    }
    var dictionary: [String:Any] {
        ["summary_scene":summaryScene.rawValue,"summary_mode":summaryMode.rawValue,"provider":service.rawValue,"output_format":outputFormat,"endpoint":endpoint,"model":model,"temperature":temperature,"max_tokens":maxTokens,"api_key":apiKey,"auto_prepare_model":autoPrepareModel,"context_length":contextLength]
    }
}
func clockString(_ seconds: Double) -> String {
    let s = max(0,Int(seconds)); return s >= 3600 ? String(format:"%d:%02d:%02d",s/3600,s/60%60,s%60) : String(format:"%02d:%02d",s/60,s%60)
}
