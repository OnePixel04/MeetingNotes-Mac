import Foundation

/// Character ranges use UTF-16, matching NSTextView. Times always come from the
/// aligner; older transcripts without word timing fall back to the paragraph.
struct TimedTextSpan: Equatable {
    var range: NSRange
    var start: Double
    var end: Double
}
struct TimedSpeech: Identifiable, Equatable {
    var segment: SpeechSegment
    var spans: [TimedTextSpan]
    var hasWordTiming: Bool
    var id: String { segment.id }
    func span(at time: Double) -> Int? {
        spans.lastIndex(where: { $0.start <= time + 0.001 }) ?? spans.indices.first
    }
    func time(atUTF16 index: Int) -> Double {
        spans.first(where: { NSLocationInRange(index, $0.range) })?.start ?? segment.start
    }
}
struct TranscriptTimeline {
    var entries: [TimedSpeech] = []
    init(_ transcript: Transcript? = nil) {
        guard let transcript else { return }
        let words = transcript.wordSegments ?? []
        var nextWord = 0
        for (paragraph,segment) in transcript.speakerSegments.enumerated() {
            let text = segment.text as NSString
            var cursor = 0
            var spans: [TimedTextSpan] = []
            while nextWord < words.count {
                let word = words[nextWord]
                if let source=word.paragraph {
                    if source>paragraph {break}
                    if source<paragraph {nextWord+=1;continue}
                }
                guard word.start.isFinite, word.end.isFinite, !word.text.isEmpty else { nextWord += 1; continue }
                if word.start < segment.start - 0.001 { nextWord += 1; continue }
                if word.start > segment.end + 0.001 || word.end > segment.end + 0.001 { break }
                let range = text.range(of: word.text, range: NSRange(location: cursor, length: text.length - cursor))
                // A zero-duration word on a boundary may belong to the next
                // speaker. Leave it for that paragraph if its text does not fit.
                if range.location == NSNotFound { break }
                spans.append(TimedTextSpan(range: range, start: word.start, end: max(word.start, word.end)))
                cursor = NSMaxRange(range)
                nextWord += 1
            }
            let aligned = !spans.isEmpty
            if aligned {
                // Attach punctuation and spaces to adjacent aligned words while
                // preserving every character of the archived paragraph.
                spans[0].range.location = 0
                for index in spans.indices {
                    let end = index + 1 < spans.count ? spans[index + 1].range.location : text.length
                    spans[index].range.length = end - spans[index].range.location
                }
            } else if text.length > 0 {
                spans = [TimedTextSpan(range: NSRange(location: 0, length: text.length), start: segment.start, end: segment.end)]
            }
            entries.append(TimedSpeech(segment: segment, spans: spans, hasWordTiming: aligned))
        }
    }
    func entry(at time: Double) -> TimedSpeech? {
        guard time.isFinite else { return nil }
        return entries.last(where: { $0.segment.start <= time && time < $0.segment.end })
            ?? entries.last(where: { $0.segment.start <= time }) ?? entries.first
    }
}
