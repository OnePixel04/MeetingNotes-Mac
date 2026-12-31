import SwiftUI
import AppKit

/// Native selectable text retains standard macOS drag-selection and Copy. A
/// simple click seeks to the aligned word, without turning each word into a link.
struct TimedTranscriptText: NSViewRepresentable {
    let speech: TimedSpeech
    let position: Double?
    var query = ""
    var seek: (Double) -> Void

    func makeNSView(context: Context) -> SeekingTextView {
        let view = SeekingTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setAccessibilityLabel("转写文字")
        return view
    }
    func updateNSView(_ view: SeekingTextView, context: Context) {
        view.onSeek = seek
        view.setSpeech(speech, activeSpan: position.flatMap { speech.span(at: $0) }, query: query)
        view.toolTip = speech.hasWordTiming ? "单击词语定位音频；拖动选择文字，⌘C 复制" : "这段录音仅有段落时间，单击可从本段起点回听"
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SeekingTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(22, ceil(layout.usedRect(for: container).height)))
    }
}

final class SeekingTextView: NSTextView {
    var onSeek: ((Double) -> Void)?
    private var speech: TimedSpeech?
    private var activeSpan: Int?
    private var searchQuery = ""

    func setSpeech(_ value: TimedSpeech, activeSpan: Int?, query: String) {
        let changed = speech != value
        if changed {
            speech = value
            let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 7
            textStorage?.setAttributedString(NSAttributedString(string: value.segment.text, attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]))
            invalidateIntrinsicContentSize()
        }
        if changed || self.activeSpan != activeSpan || searchQuery != query {
            self.activeSpan = activeSpan
            searchQuery = query
            guard let storage = textStorage else { return }
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            let text = value.segment.text
            var start = text.startIndex
            while !query.isEmpty, start < text.endIndex,
                  let match = libraryMatch(String(text[start...]),query) {
                let slice = String(text[start...])
                let relative = NSRange(match,in:slice)
                let offset = NSRange(text.startIndex..<start,in:text).length
                let range = NSRange(location:offset+relative.location,length:relative.length)
                storage.addAttribute(.backgroundColor,value:NSColor.systemYellow.withAlphaComponent(0.30),range:range)
                guard let matched = Range(range,in:text) else { break }
                start = matched.upperBound
            }
            if let activeSpan, value.spans.indices.contains(activeSpan) {
                storage.addAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.18), range: value.spans[activeSpan].range)
            }
            storage.endEditing()
        }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
        guard event.clickCount == 1, selectedRange().length == 0,
              !event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.command),
              let speech, let container = textContainer, let layout = layoutManager else { return }
        let location = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: location, in: container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).insetBy(dx: -2, dy: -3).contains(location) else { return }
        onSeek?(speech.time(atUTF16: layout.characterIndexForGlyph(at: glyph)))
    }
}
