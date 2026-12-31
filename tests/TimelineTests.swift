import Foundation

@main enum TimelineTests {
    static var passed = 0
    static func check(_ name: String, _ test: () throws -> Void) rethrows {
        try test();passed += 1;print("PASS \(name)")
    }
    static func transcript(_ segments: [SpeechSegment], _ words: [AlignedWord]? = nil) -> Transcript {
        Transcript(text:segments.map(\.text).joined(),durationSeconds:100,processingSeconds:1,
            speakerSegments:segments,speakers:["发言人1","发言人2"],warnings:[],truncated:false,wordSegments:words)
    }
    static func segment(_ start:Double,_ end:Double,_ text:String,_ speaker:String = "发言人1") -> SpeechSegment {
        SpeechSegment(start:start,end:end,text:text,speaker:speaker,needsReview:false)
    }
    static func main() throws {
        check("punctuation and word-specific seek") {
            let t = TranscriptTimeline(transcript([segment(1,4,"你好，大家。")],[
                AlignedWord(start:1,end:2,text:"你好"),AlignedWord(start:3,end:4,text:"大家")]))
            assert(t.entries[0].hasWordTiming)
            assert(t.entries[0].spans.map(\.range) == [NSRange(location:0,length:3),NSRange(location:3,length:3)])
            assert(t.entries[0].time(atUTF16:4) == 3)
        }
        check("UTF16 ranges for emoji and English spaces") {
            let t = TranscriptTimeline(transcript([segment(0,4,"Hi 👋，Alice!")],[
                AlignedWord(start:0,end:1,text:"Hi"),AlignedWord(start:1,end:2,text:"👋"),AlignedWord(start:3,end:4,text:"Alice")]))
            assert(t.entries[0].spans[1].range == NSRange(location:3,length:3))
            assert(t.entries[0].time(atUTF16:8) == 3)
        }
        check("point timestamps at speaker boundary are assigned once") {
            let t = TranscriptTimeline(transcript([segment(0,1,"甲。"),segment(1,2,"乙。","发言人2")],[
                AlignedWord(start:0,end:1,text:"甲"),AlignedWord(start:1,end:1,text:"乙")]))
            assert(t.entries.map { $0.spans.count } == [1,1])
            assert(t.entries[1].time(atUTF16:0) == 1)
            assert(t.entry(at:1)?.segment.speaker == "发言人2")
        }
        check("repeated words retain distinct positions") {
            let t = TranscriptTimeline(transcript([segment(0,5,"是，是的。")],[
                AlignedWord(start:0,end:1,text:"是"),AlignedWord(start:3,end:5,text:"是的")]))
            assert(t.entries[0].time(atUTF16:0) == 0)
            assert(t.entries[0].time(atUTF16:2) == 3)
        }
        check("silence, before start and after end keep a useful paragraph") {
            let t = TranscriptTimeline(transcript([segment(2,4,"开始"),segment(10,12,"继续")]))
            assert(t.entry(at:0)?.segment.start == 2)
            assert(t.entry(at:8)?.segment.start == 2)
            assert(t.entry(at:99)?.segment.start == 10)
            assert(t.entry(at:.nan) == nil)
        }
        check("old transcript without aligned words falls back honestly") {
            let t = TranscriptTimeline(transcript([segment(5,9,"只有段落时间")]))
            assert(!t.entries[0].hasWordTiming)
            assert(t.entries[0].time(atUTF16:4) == 5)
            assert(t.entries[0].span(at:8) == 0)
        }
        check("empty transcript and invalid aligner entries") {
            assert(TranscriptTimeline().entry(at:0) == nil)
            let t = TranscriptTimeline(transcript([segment(0,1,"正常")],[AlignedWord(start:.nan,end:1,text:"错误"),AlignedWord(start:0,end:1,text:"正常")]))
            assert(t.entries[0].spans.count == 1)
            assert(t.entries[0].hasWordTiming)
        }
        if CommandLine.arguments.count > 1 {
            let decoder = JSONDecoder();decoder.keyDecodingStrategy = .convertFromSnakeCase
            let jobs = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("jobs")
            var records = 0, wordCount = 0
            for file in try FileManager.default.contentsOfDirectory(at:jobs,includingPropertiesForKeys:nil) where file.pathExtension == "json" {
                guard let job = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any],
                    let output = job["output_dir"] as? String else { continue }
                let path = URL(fileURLWithPath:output).appendingPathComponent("transcript.json")
                guard FileManager.default.fileExists(atPath:path.path) else { continue }
                let raw = try Data(contentsOf:path)
                let transcript = try decoder.decode(Transcript.self,from:raw)
                let t = TranscriptTimeline(transcript)
                check("archived transcript \(records + 1) exact word mapping") {
                    assert(t.entries.count == transcript.speakerSegments.count)
                    assert(t.entries.flatMap(\.spans).count == transcript.wordSegments?.count)
                    assert(t.entries.allSatisfy(\.hasWordTiming))
                    assert(t.entries.map(\.segment.text) == transcript.speakerSegments.map(\.text))
                    assert(t.entries.flatMap(\.spans).map(\.start) == transcript.wordSegments?.map(\.start))
                }
                records += 1;wordCount += transcript.wordSegments?.count ?? 0
            }
            print("Verified \(records) archived transcripts, \(wordCount) aligned words; no archive files modified.")
        }
        print("\(passed) timeline checks passed")
    }
}
