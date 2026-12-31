import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var lib: Library
    var body: some View {
        NavigationSplitView {
            Sidebar(lib:lib).navigationSplitViewColumnWidth(min:210,ideal:250,max:340)
        } detail: {
            Group { if lib.discovering { Discover(lib:lib,page:lib.discovery) } else { Conversation(lib:lib) } }
                .toolbar {
                    ToolbarItem(placement:.navigation) { ModelPicker(lib:lib) }
                    if #available(macOS 26,*) { ToolbarSpacer(.flexible) }
                    ToolbarItem(placement:.primaryAction) { MemoryStatus(lib:lib) }
                    ToolbarItem(placement:.primaryAction) { more }
                }
                .toolbar(removing:.title)
                // The window toolbar's own background would run across the sidebar too.
                .overlay(alignment:.top) { Color.clear.frame(height:0).background(Ink.canvas,ignoresSafeAreaEdges:.top) }
        }
        .frame(minWidth:760,minHeight:520).tint(Ink.accent)
        .sheet(item:$lib.sheet) { sheet in
            switch sheet {
            case .settings: ModelSettings(lib:lib)
            case .runtimes: RuntimeManager(family:lib.model.family,models:lib.models)
            case .add: AddModel(lib:lib)
            }
        }
        .modifier(ChatAlerts(lib:lib))
        .onExitCommand { if lib.replying { lib.stop() } }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in lib.unload() }
    }
    private var more: some View {
        Menu {
            if let chat = lib.openChat {
                Button("Rename Chat…") { lib.renaming = chat }
                Button("Move Chat to Trash…") { lib.deleting = chat }.disabled(chat.id == lib.running)
                Divider()
            }
            if lib.model.pi == true { Button("Open Pi in a Project…") { lib.chooseProject() }.disabled(lib.running != nil) }
            Button("Model Settings…") { lib.sheet = .settings }.disabled(!lib.model.installed || lib.replying)
            Divider()
            if let port = lib.model.port {
                Button("Copy Local API Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("http://127.0.0.1:\(port)/v1",forType:.string)
                }.disabled(!lib.modelIsLoaded)
                if lib.model.web == true {
                    Button("Open llama.cpp in Browser") { NSWorkspace.shared.open(URL(string:"http://127.0.0.1:\(port)")!) }.disabled(!lib.modelIsLoaded)
                }
                Divider()
            }
            Button("Show Model in Finder") { NSWorkspace.shared.open(lib.model.folder) }.disabled(!lib.model.installed)
            Button("Show Chats in Finder") { NSWorkspace.shared.open(lib.files.directory) }
        } label: { Image(systemName:"ellipsis") }
            .menuIndicator(.hidden).help("More").accessibilityLabel("More actions")
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct LocalModelsApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var lib = Library()
    init() { signal(SIGPIPE,SIG_IGN) }
    var body: some Scene {
        Window("Local Models",id:"library") {
            ContentView(lib:lib).onDisappear { lib.unload() }
        }
        .defaultSize(width:1120,height:760).windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("New Chat") { lib.newChat() }.keyboardShortcut("n")
                Divider()
                Button("Rename Chat…") { lib.renaming = lib.openChat }.disabled(lib.openChat == nil)
                Button("Move Chat to Trash…") { lib.deleting = lib.openChat }.disabled(lib.openChat == nil || lib.current == lib.running)
            }
            CommandGroup(replacing:.appSettings) {
                Button("Model Settings…") { lib.sheet = .settings }.keyboardShortcut(",").disabled(!lib.model.installed || lib.replying)
            }
            SidebarCommands()
            CommandMenu("Model") {
                Button("Choose Model…") { lib.picking = true }.keyboardShortcut("m",modifiers:[.command,.shift])
                ForEach(Array(lib.models.enumerated()),id:\.element.id) { i,item in
                    Button(item.title) { lib.choose(item) }.keyboardShortcut(i < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(i+1)"))) : nil)
                }
                Divider()
                Button("Load") { lib.load() }.disabled(lib.modelIsLoaded || lib.running != nil || !lib.model.installed)
                Button("Unload") { lib.unload() }.keyboardShortcut("u",modifiers:[.command,.shift]).disabled(lib.phase == .idle)
                Button("Stop Reply") { lib.stop() }.keyboardShortcut(".").disabled(!lib.replying)
                Divider()
                Button("Discover Models") { lib.discovering = true }.keyboardShortcut("d",modifiers:[.command,.shift])
                Button("Add from This Mac…") { lib.sheet = .add }
                Button("Runtimes…") { lib.sheet = .runtimes }
            }
        }
    }
}
