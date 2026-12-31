import SwiftUI
import AppKit

@MainActor final class AppDelegate:NSObject,NSApplicationDelegate {
    static let store = LibraryStore()
    static var customIconLoaded = false
    static var customIcon:NSImage?
    private var menuObservers:[NSObjectProtocol] = []
    private var selectionKeyMonitor:Any?
    static func applyApplicationIcon() {
        // Keep Dock rendering owned by Launch Services, matching the bundle icon.
        // Assigning the raw ICNS at runtime bypasses the system's icon sizing.
        customIcon = NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)
        customIconLoaded = customIcon?.isValid == true
    }

    func applicationDidFinishLaunching(_ notification:Notification) {
        Self.applyApplicationIcon()
        DispatchQueue.main.async { Self.applyApplicationIcon() }
        selectionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
            let handled:Bool = MainActor.assumeIsolated {
                if Self.store.showRecorder || Self.store.panel != nil {return false}
                let flags = event.modifierFlags
                guard flags.contains(.command),!flags.contains(.shift),!flags.contains(.option),!flags.contains(.control),
                    event.charactersIgnoringModifiers?.lowercased() == "a",
                    let window = NSApp.keyWindow ?? NSApp.mainWindow,
                    window.title == "会议记录",window.attachedSheet == nil,
                    !(window.firstResponder is NSTextView) else { return false }
                Self.store.selectAllVisible()
                return true
            }
            return handled ? nil : event
        }
        menuObservers.append(NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main) { _ in
            MainActor.assumeIsolated { Self.store.menuTracking = true }
        })
        menuObservers.append(NotificationCenter.default.addObserver(forName:NSMenu.didEndTrackingNotification,object:nil,queue:.main) { _ in
            MainActor.assumeIsolated { Self.store.menuTracking = false }
        })
        menuObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { _ in
            MainActor.assumeIsolated {
                let mic = Self.store.microphone
                if mic.active {mic.stop();mic.warning = "电脑将进入睡眠，录音已停止，请检查草稿。"}
            }
        })
        Self.store.bootstrap()
    }
    func applicationDidBecomeActive(_ notification:Notification) { Self.applyApplicationIcon() }
    static func showAbout() {
        applyApplicationIcon()
        var options:[NSApplication.AboutPanelOptionKey:Any] = [:]
        if let customIcon { options[.applicationIcon] = customIcon }
        options[.credits] = NSAttributedString(string:"开发人员：OnePixel04",attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options:options)
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        let mic = Self.store.microphone
        guard mic.active else {return .terminateNow}
        let alert = NSAlert()
        alert.messageText = "录音尚未结束"
        alert.informativeText = "退出会结束录音并保留草稿。下次可从新建录音窗口继续转写。"
        alert.addButton(withTitle:"返回录音")
        alert.addButton(withTitle:"保存草稿并退出")
        guard alert.runModal() == .alertSecondButtonReturn else {return .terminateCancel}
        mic.stop()
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { false }
}
@main struct MeetingNotesApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = AppDelegate.store
    var body:some Scene {
        Window("会议记录",id:"library") {
            ContentView().environmentObject(store)
                .frame(minWidth:1000,minHeight:700)
        }
        .defaultSize(width:1280,height:850)
        .windowStyle(.automatic)
        .commands {
            CommandGroup(replacing:.appInfo) { Button("关于会议记录",action:AppDelegate.showAbout) }
            CommandGroup(after:.newItem) {
                Button("新建录音…",action:store.newRecording).keyboardShortcut("n").disabled(!store.ready || store.showRecorder || store.panel != nil)
                Button("导入录音…",action:store.chooseAudio).keyboardShortcut("o").disabled(store.showRecorder || store.panel != nil)
                Button("搜索资料库") { NotificationCenter.default.post(name:.searchLibrary,object:nil) }.keyboardShortcut("f").disabled(store.showRecorder || store.panel != nil)
                Button("刷新资料库") { Task { await store.refresh() } }.keyboardShortcut("r").disabled(store.panel != nil)
            }
        }
        Settings {
            SettingsView().environmentObject(store)
        }
        .windowResizability(.contentSize)
    }
}
