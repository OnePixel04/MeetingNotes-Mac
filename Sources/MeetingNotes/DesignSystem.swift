import SwiftUI
import AppKit

enum DesignTokens {
    enum Radius {
        static let control: CGFloat = 7
        static let card: CGFloat = 10
        static let panel: CGFloat = 12
        static let sheet: CGFloat = 16
    }

    enum ColumnWidth {
        static let sidebarMin: CGFloat = 185
        static let sidebarIdeal: CGFloat = 212
        static let sidebarMax: CGFloat = 260

        static let listMin: CGFloat = 268
        static let listIdeal: CGFloat = 304
        static let listMax: CGFloat = 380
    }
}

// Scope motion to the element that changed. Never interpolate recording or playback clocks.
enum AppMotion {
    static let selection = Animation.spring(duration:0.31,bounce:0.045)
    static let reading = Animation.timingCurve(0.20,0.76,0.24,1,duration:0.21)
    static let present = Animation.smooth(duration:0.34)
    static let dismiss = Animation.timingCurve(0.42,0,0.30,1,duration:0.27)
    static let feedback = Animation.timingCurve(0.20,0,0.15,1,duration:0.15)
    static let reveal = Animation.timingCurve(0.18,0.78,0.22,1,duration:0.25)
    static let navigation = Animation.spring(duration:0.32,bounce:0.08)
    static let fold = Animation.smooth(duration:0.34)
    static let unfold = Animation.spring(duration:0.39,bounce:0.025)
}

private struct ElementMotion<Key:Equatable>:ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let curve:Animation
    let value:Key
    func body(content:Content)->some View {
        content.animation(reduced ? nil : curve,value:value)
    }
}

extension View {
    func motion<Key:Equatable>(_ curve:Animation,when value:Key)->some View {
        modifier(ElementMotion(curve:curve,value:value))
    }
}

// Animate only the new content. Retain the actual reader, its playback and scroll state.
private struct ReaderArrival<Key:Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let key:Key
    let lift:Double
    func body(content:Content)->some View {
        content.keyframeAnimator(initialValue:1.0,trigger:key) { [reduced,lift] view, progress in
            view.opacity(reduced ? 1 : 0.58 + progress * 0.42)
                .offset(y:reduced ? 0 : (1-progress)*lift)
        } keyframes: { _ in
            MoveKeyframe(0.0)
            CubicKeyframe(1.0,duration:0.23)
        }
    }
}

extension View {
    func readerArrival<Key:Equatable>(_ key:Key,lift:Double = 5)->some View {
        modifier(ReaderArrival(key:key,lift:lift))
    }
}

enum LibraryPanel: Equatable {
    case importing, folder, title, tags, rule, tasks, segment, names, speaker, minutes
}

extension LibraryStore {
    var panel:LibraryPanel? {
        if importPresented {return .importing}
        if folderEditor != nil {return .folder}
        if titleEditor != nil {return .title}
        if tagEditor != nil {return .tags}
        if ruleEditor != nil {return .rule}
        if showTasks {return .tasks}
        if segmentEditor != nil {return .segment}
        if namesEditor != nil {return .names}
        if speakerToRename != nil {return .speaker}
        if minutesDraft != nil {return .minutes}
        return nil
    }

    func captureOrigin() {
        panelPoint=nil
        guard let canvas=panelAnchor.canvas, let window=canvas.window,
              let event=NSApp.currentEvent, event.window === window,
              [.leftMouseUp,.leftMouseDown,.rightMouseUp,.rightMouseDown].contains(event.type) else {return}
        let local=canvas.convert(event.locationInWindow,from:nil)
        panelPoint=CGPoint(x:local.x,y:canvas.isFlipped ? local.y : canvas.bounds.height-local.y)
    }

    func closePanel(_ current:LibraryPanel) {
        guard panel == current else {return}
        switch current {
        case .importing: importPresented=false;pendingImports=[]
        case .folder: folderEditor=nil
        case .title: titleEditor=nil
        case .tags: tagEditor=nil
        case .rule: ruleEditor=nil
        case .tasks: showTasks=false
        case .segment: segmentEditor=nil
        case .names: namesEditor=nil
        case .speaker: speakerToRename=nil
        case .minutes: minutesDraft=nil
        }
    }
}

struct PanelDismiss:Equatable {
    weak var store:LibraryStore?
    var panel:LibraryPanel?
    static func == (lhs:Self,rhs:Self)->Bool {lhs.store === rhs.store && lhs.panel == rhs.panel}
    @MainActor func callAsFunction() {
        if let panel { store?.closePanel(panel) }
    }
}

extension EnvironmentValues {
    @Entry var closeLibraryPanel = PanelDismiss()
}

struct LibraryPanelLayer:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.accessibilityReduceTransparency) var opaque

    @ViewBuilder func editor(_ current:LibraryPanel) -> some View {
        switch current {
        case .importing: EmptyView() // presented by the native sheet
        case .folder: if let item=store.folderEditor {FolderEditor(request:item)}
        case .title: if let item=store.titleEditor {RecordingTitleEditor(record:item)}
        case .tags: if let item=store.tagEditor {TagEditor(record:item)}
        case .rule: if let item=store.ruleEditor {SmartRuleEditor(rule:item)}
        case .tasks: TaskBoard()
        case .segment: if let item=store.segmentEditor {SegmentEditor(request:item)}
        case .names: if let item=store.namesEditor {SpeakerEditor(record:item)}
        case .speaker: if let item=store.speakerToRename {SpeakerNameEditor(target:item)}
        case .minutes: if let text=store.minutesDraft {MinutesEditor(text:text)}
        }
    }

    private var overlayPanel:LibraryPanel? {
        store.panel == .importing ? nil : store.panel
    }
    func transition(_ current:LibraryPanel,size:CGSize)->AnyTransition {
        if reduced {return .identity}
        let center=CGPoint(x:size.width/2,y:size.height/2)
        let origin=store.panelPoint ?? center
        let scale:CGFloat = origin == center ? 0.94 : 0.075
        return AnyTransition.scale(scale:scale)
            .combined(with:.offset(x:origin.x-center.x,y:origin.y-center.y))
            .combined(with:.opacity)
    }

    @ViewBuilder private func surface(_ current:LibraryPanel) -> some View {
        let shape=RoundedRectangle(cornerRadius:24,style:.continuous)
        let content=editor(current)
            .environment(\.closeLibraryPanel,PanelDismiss(store:store,panel:current))
            .clipShape(shape)
        content.background {
            if opaque {shape.fill(Color(nsColor:.windowBackgroundColor))}
            else {Color.clear.glassEffect(.regular,in:shape)}
        }
    }

    var body:some View {
        GeometryReader { proxy in
            let size=proxy.size
            ZStack {
                Color.black.opacity(overlayPanel == nil ? 0 : 0.105)
                    .ignoresSafeArea(.container,edges:.top)
                    .contentShape(Rectangle()).onTapGesture {}
                    .accessibilityHidden(true)
                if let current=overlayPanel {
                    surface(current)
                        .accessibilityAddTraits(.isModal)
                        .frame(width:size.width,height:size.height)
                        .transition(transition(current,size:size))
                        .zIndex(1)
                }
            }
            .animation(reduced ? nil : (overlayPanel == nil ? AppMotion.dismiss : AppMotion.present),value:overlayPanel)
        }
        .background(RecorderMarker(anchor:store.panelAnchor,toolbar:false))
        .allowsHitTesting(overlayPanel != nil)
    }
}
