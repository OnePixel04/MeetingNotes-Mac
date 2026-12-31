import Foundation
import SwiftUI

enum SearchField: String, CaseIterable, Identifiable {
    case all = "全部", metadata = "标题与标签", transcript = "逐字稿", minutes = "纪要"
    var id: String { rawValue }
}

struct SearchHit: Equatable, Identifiable {
    var field: SearchField
    var snippet: String
    var start: Double?
    var term:String?
    var occurrence=0
    var id: String { "\(occurrence)|\(field.rawValue)|\(start ?? -1)|\(snippet)" }
}

struct SearchMatch: Identifiable {
    var record: MeetingRecord
    var hits: [SearchHit]
    var score: Int
    var id: String { record.id }
}

struct SearchJump: Equatable {
    var recordId: String
    var hit: SearchHit
    var query: String
    var token = UUID()
}

enum LibraryLocation: Hashable {
    case smart(UUID), all, archive, folder(String), source(String), tag(String)
}

private let matchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

func libraryMatch(_ text: String, _ query: String) -> Range<String.Index>? {
    guard !query.isEmpty else { return nil }
    return text.range(of:query,options:matchOptions)
}

func highlightedRanges(_ text:String, query:String) -> [Range<String.Index>] {
    var ranges = [Range<String.Index>]()
    for term in Set(query.split(whereSeparator: { $0.isWhitespace })) {
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of:term, options:matchOptions, range:cursor..<text.endIndex),
              !range.isEmpty {
            ranges.append(range)
            cursor = range.upperBound
        }
    }
    var merged = [Range<String.Index>]()
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
        if let last = merged.last, last.upperBound >= range.lowerBound {
            merged[merged.count-1] = last.lowerBound..<max(last.upperBound,range.upperBound)
        } else { merged.append(range) }
    }
    return merged
}

func highlightSearch(_ text:String, query:String, selected:Bool = false) -> Text {
    var result = Text("")
    var cursor = text.startIndex
    for range in highlightedRanges(text,query:query) {
        let prefix = String(text[cursor..<range.lowerBound])
        let match = Text(String(text[range])).bold()
        let highlight = selected ? match.underline() : match.foregroundColor(.accentColor)
        result = Text("\(result)\(prefix)\(highlight)")
        cursor = range.upperBound
    }
    return Text("\(result)\(String(text[cursor...]))")
}

actor LibrarySearchIndex {
    private struct TranscriptExcerpt {
        var start: Double
        var text: String
    }
    private struct CachedBody<Value> {
        var url: URL
        var modified: Date?
        var length: Int?
        var body: Value
        func matches(_ url: URL, _ values: URLResourceValues) -> Bool {
            self.url == url && modified == values.contentModificationDate && length == values.fileSize
        }
    }
    private var transcripts: [String:CachedBody<[TranscriptExcerpt]>] = [:]
    private var minutes: [String:CachedBody<String>] = [:]

    func search(_ records: [MeetingRecord], query: String, field: SearchField, library: NativeLibrary) throws -> [SearchMatch] {
        let ids = Set(records.map(\.id))
        transcripts = transcripts.filter { ids.contains($0.key) }
        minutes = minutes.filter { ids.contains($0.key) }
        var matches: [SearchMatch] = []
        let terms = query.split(whereSeparator:{$0.isWhitespace}).map(String.init)
        for record in records {
            try Task.checkCancellation()
            var hits: [SearchHit] = []
            var score = 0
            var seenMetadata = Set<String>()
            for term in terms {
                let before=hits.count
                func collect(_ text:String,_ type:SearchField,_ start:Double?=nil) {
                    var cursor=text.startIndex
                    while cursor<text.endIndex,let match=text.range(of:term,options:matchOptions,range:cursor..<text.endIndex),match.upperBound>cursor {
                        let lo=text.index(match.lowerBound,offsetBy:-12,limitedBy:text.startIndex) ?? text.startIndex
                        let hi=text.index(match.upperBound,offsetBy:26,limitedBy:text.endIndex) ?? text.endIndex
                        let snippet=(lo==text.startIndex ? "" : "…")+String(text[lo..<hi]).replacingOccurrences(of:"\n",with:" ")+(hi==text.endIndex ? "" : "…")
                        hits.append(SearchHit(field:type,snippet:snippet,start:start,term:term,occurrence:hits.count))
                        cursor=match.upperBound
                    }
                }
                if field == .all || field == .metadata {
                    let fields = [("标题",record.title),("文件夹",record.filingFolder ?? ""),("项目",record.project),("来源",record.sourceLabel)]
                        + record.tags.map { ("标签",$0) } + record.speakerNames.values.map { ("发言人",$0) }
                    for (label,value) in fields where libraryMatch(value,term) != nil {
                        hits.append(SearchHit(field:.metadata,snippet:label+" · "+value,term:term,occurrence:hits.count))
                        score=max(score,label=="标题" ? 3:2)
                    }
                }
                if field == .all || field == .transcript {
                    for row in transcript(for:record,library:library) {try Task.checkCancellation();collect(row.text,.transcript,row.start)}
                }
                if field == .all || field == .minutes,let text=minutesText(for:record,library:library) {collect(text,.minutes)}
                if hits.count == before {hits=[];break}
            }
            // Test every term first. Only identical metadata lines share one visible hit.
            hits = hits.filter { $0.field != .metadata || seenMetadata.insert($0.snippet).inserted }
            if !hits.isEmpty { matches.append(SearchMatch(record:record,hits:hits,score:score)) }
        }
        return matches.sorted { left,right in
            left.score == right.score ? left.record.createdAt > right.record.createdAt : left.score > right.score
        }
    }

    private func transcript(for record: MeetingRecord, library: NativeLibrary) -> [TranscriptExcerpt] {
        guard let id = record.jobId,library.validID(id),
              let job = try? NativeLibrary.object(library.jobDirectory().appendingPathComponent(id+".json")),
              let output = job["output_dir"] as? String,
              let path = try? library.inside(URL(fileURLWithPath:output).appendingPathComponent("transcript.json").path,
                                            folder:URL(fileURLWithPath:record.archiveDir)),
              let values = try? path.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else { return [] }
        if let cached = transcripts[record.id],cached.matches(path,values) { return cached.body }
        guard let object = try? NativeLibrary.object(path) else { return [] }
        var excerpts = (object["speaker_segments"] as? [[String:Any]] ?? []).compactMap { row -> TranscriptExcerpt? in
            guard let text = row["text"] as? String,let start = row["start"] as? Double else { return nil }
            return TranscriptExcerpt(start:start,text:text)
        }
        if excerpts.isEmpty,let text = object["text"] as? String { excerpts.append(TranscriptExcerpt(start:0,text:text)) }
        transcripts[record.id] = CachedBody(url:path,modified:values.contentModificationDate,length:values.fileSize,body:excerpts)
        return excerpts
    }

    private func minutesText(for record: MeetingRecord, library: NativeLibrary) -> String? {
        guard let file = record.minutesPath,
              let path = try? library.inside(file,folder:URL(fileURLWithPath:record.archiveDir)),
              let values = try? path.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else { return nil }
        if let cached = minutes[record.id],cached.matches(path,values) { return cached.body }
        guard let text = try? String(contentsOf:path,encoding:.utf8) else { return nil }
        minutes[record.id] = CachedBody(url:path,modified:values.contentModificationDate,length:values.fileSize,body:text)
        return text
    }
}
