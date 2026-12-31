import SwiftUI
import AppKit
typealias Stored<Value> = SwiftUI.State<Value>

private let pine = Color(nsColor:NSColor(name:nil) { appearance in
    appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
    ? NSColor(srgbRed:0.27,green:0.82,blue:0.72,alpha:1)
    : NSColor(srgbRed:0.015,green:0.42,blue:0.36,alpha:1)
})
private let paper = Color(nsColor:.textBackgroundColor)
private let line = Color(nsColor:.separatorColor)

struct Mark: View {
    var body: some View {
        Image(systemName:"square.3.layers.3d")
            .font(.system(size:38,weight:.medium)).symbolRenderingMode(.hierarchical)
            .foregroundStyle(pine)
            .accessibilityHidden(true)
    }
}

struct Sidebar: View {
    @ObservedObject var lib: Library
    @Stored private var runtimes = false
    @Stored var search = ""
    @Stored var deleting: Chat?
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("Local Models").font(.system(size:18,weight:.semibold))
                Spacer()
                Button { lib.newChat() } label: { Image(systemName:"square.and.pencil").font(.system(size:16)) }
                    .buttonStyle(.borderless).help("New chat  ⌘N").accessibilityLabel("New chat").disabled(lib.busy)
            }.padding(.horizontal,20).frame(height:58)
            Picker("",selection:$lib.tab) {
                Text("Models").tag(0)
                Text("Chats").tag(1)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal,14)
            if lib.tab == 0 {
                ScrollView {
                    VStack(spacing:2) {
                        ForEach(lib.models) { item in
                            let selected = item.id == lib.model.id
                            Button {
                                if !selected { lib.select(item) }
                            } label: {
                                HStack(spacing:6) {
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(item.name).font(.system(size:13.5,weight:.medium))
                                        Text(item.variant).font(.system(size:11.5)).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:2)
                                    if selected && lib.phase != .idle {
                                        Circle().fill(pine).frame(width:6,height:6)
                                    }
                                    Text(item.engine).foregroundStyle(selected ? pine : Color.secondary).font(.system(size:11,weight:.medium))
                                }
                                .padding(.horizontal,11).frame(height:52)
                                .background(selected ? pine.opacity(0.13) : .clear,in:RoundedRectangle(cornerRadius:10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(lib.busy && !selected)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help("\(item.size) on disk · \(item.engine)")
                            .contextMenu {
                                Button("Show model in Finder") { NSWorkspace.shared.open(item.folder) }
                            }
                        }
                    }.padding(.horizontal,10).padding(.vertical,12)
                }
            } else {
                TextField("Search chats",text:$search).textFieldStyle(.roundedBorder).padding(.horizontal,14).padding(.top,12)
                let results = lib.chats.filter { c in
                    search.isEmpty || c.turns.contains { $0.content.localizedCaseInsensitiveContains(search) }
                }
                if results.isEmpty {
                    Text(search.isEmpty ? "After you send a message, your chat will appear here." : "No matching chats.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(20)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(results) { c in
                                HStack(spacing:4) {
                                    Button { lib.open(c) } label: {
                                        VStack(alignment:.leading,spacing:5) {
                                            Text(c.title).font(.system(size:13,weight:.medium)).lineLimit(1)
                                            HStack {
                                                Text(lib.models.first { $0.id == c.model }?.label ?? c.model)
                                                Spacer()
                                                Text(c.date.formatted(.dateTime.month(.abbreviated).day()))
                                            }.font(.caption).foregroundStyle(.secondary)
                                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    Button { deleting = c } label: { Image(systemName:"trash").foregroundStyle(.secondary) }
                                        .buttonStyle(.borderless).accessibilityLabel("Move chat to Trash").help("Move chat to Trash")
                                }
                                .padding(11).background(lib.chat.id == c.id ? pine.opacity(0.13) : .clear,in:RoundedRectangle(cornerRadius:10))
                                .disabled(lib.busy)
                            }
                        }.padding(10)
                    }
                }
            }
            Divider()
            HStack {
                Button { NSWorkspace.shared.open(Locations.agents) } label: {
                    Label("Agents",systemImage:"folder").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Open your model folders")
                Spacer()
                Button { runtimes = true } label: {
                    Label("Runtimes",systemImage:"gearshape.2")
                }.buttonStyle(.plain).help("Manage and update runtimes")
                  .sheet(isPresented:$runtimes) { RuntimeManager(family:lib.model.family,models:lib.models) }
            }.padding(.horizontal,20).frame(height:47)
        }
        .frame(width:264)
        .background(Color(nsColor:.windowBackgroundColor))
        .alert("Move this chat to Trash?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),presenting:deleting) { item in
            Button("Cancel",role:.cancel) {}
            Button("Move to Trash",role:.destructive) { lib.remove(item) }
        } message: { Text($0.title) }
    }
}

struct Header: View {
    @Stored private var settings = false
    @ObservedObject var lib: Library
    var body: some View {
        HStack(spacing:14) {
            VStack(alignment:.leading,spacing:4) {
                Text(lib.model.name).font(.system(size:16,weight:.semibold)).lineLimit(1)
                HStack(spacing:5) {
                    if lib.phase == .loading || lib.phase == .stopping {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(lib.phase == .idle ? Color.secondary.opacity(0.55) : pine).frame(width:7,height:7)
                    }
                    Text(lib.phase.rawValue)
                    Text("·  \(lib.model.engine)  ·  \(lib.model.variant)").lineLimit(1)
                }.font(.system(size:12)).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            Button { settings = true } label: { Image(systemName:"slider.horizontal.3") }
                .accessibilityLabel("Model settings").help("Model settings").disabled(lib.busy)
                .sheet(isPresented:$settings) { ModelSettings(lib:lib) }
            if lib.model.pi == true {
                Button { lib.chooseProject() } label: { Label("Open Pi…",systemImage:"terminal") }
                    .disabled(lib.busy).help("Choose a project and open Pi in Terminal")
            }
            if lib.phase == .idle {
                Button("Load") { lib.load() }.help("Load this model into memory")
            } else {
                Button(lib.phase == .loading ? "Cancel" : "Unload") { lib.unload() }
                    .disabled(lib.phase == .stopping).help("Stop the model and release memory, including any Pi connection")
            }
            Menu {
                Button("New chat") { lib.newChat() }.disabled(lib.busy)
                Button("Show model in Finder") { NSWorkspace.shared.open(lib.model.folder) }
                Button("Show saved chats in Finder") { NSWorkspace.shared.open(lib.files.directory) }
                if let port = lib.model.port {
                    Button("Copy local API address") { copyText("http://127.0.0.1:\(port)/v1") }.disabled(lib.phase != .ready)
                }
                if lib.model.id == "qwen4" {
                    Button("Open llama.cpp in browser") { NSWorkspace.shared.open(URL(string:"http://127.0.0.1:9931")!) }
                        .disabled(lib.phase != .ready)
                }
            } label: { Image(systemName:"ellipsis.circle").font(.system(size:16)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions")
        }.padding(.horizontal,23).frame(height:72)
    }
}

func copyText(_ value:String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value,forType:.string)
}

struct StartChat: View {
    private var summary: String {
        let context = lib.options.context.formatted() + " token context"
        switch lib.model.id {
        case "muse": return lib.options.helper ? lib.model.detail : "DFlash assistant off"
        case "flint": return "rec · " + lib.options.profile.capitalized + " · " + context
        case "inkling", "qwen4": return lib.model.engine + " · " + context
        default: return lib.model.detail
        }
    }
    @ObservedObject var lib: Library
    var body: some View {
        VStack(spacing:12) {
            Spacer()
            Mark().padding(.bottom,6)
            Text(lib.model.label).font(.system(size:29,weight:.semibold))
            Text(summary).font(.system(size:14)).foregroundStyle(.secondary)
            Text("\(lib.model.size) on disk").font(.callout).foregroundStyle(.secondary)
            if lib.options.version != "original" {
                Text("Runtime  " + lib.options.displayVersion).font(.callout).foregroundStyle(.secondary)
            }
            if lib.phase == .loading {
                Text("Loading \(lib.model.name)…").foregroundStyle(pine).padding(.top,10)
            } else if let recent = lib.chats.first(where: { $0.model == lib.model.id }) {
                Button { lib.open(recent) } label: {
                    Label("Resume “\(recent.title.prefix(38))\(recent.title.count > 38 ? "…" : "")”",systemImage:"clock.arrow.circlepath")
                        .lineLimit(1).foregroundStyle(pine)
                }.buttonStyle(.plain).padding(.top,10).disabled(lib.busy)
            }
            Spacer()
        }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.horizontal,25)
    }
}

struct Message: View {
    let turn: Turn
    let author: String
    let active: Bool
    let retry: (() -> Void)?
    @Stored private var copied = false
    var body: some View {
        VStack(alignment:turn.user ? .trailing : .leading,spacing:8) {
            if !turn.user {
                HStack(spacing:7) {
                    Image(systemName:"square.3.layers.3d").foregroundStyle(pine)
                    Text(author).font(.system(size:13,weight:.semibold))
                    if !active && !turn.content.isEmpty {
                        Button {
                            copyText(turn.content)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { copied = false }
                        } label: { Image(systemName:copied ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Copy answer").accessibilityLabel("Copy answer")
                    }
                }
            }
            if !turn.content.isEmpty {
                Text(verbatim:turn.content).textSelection(.enabled).font(.system(size:15))
                    .lineSpacing(4).fixedSize(horizontal:false,vertical:true)
                    .padding(.vertical,turn.user ? 11 : 0).padding(.horizontal,turn.user ? 15 : 0)
                    .background(turn.user ? pine.opacity(0.1) : .clear,in:RoundedRectangle(cornerRadius:16))
            }
            if active && turn.content.isEmpty {
                HStack { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
            } else if turn.partial && !active {
                HStack {
                    Text("Reply interrupted").foregroundStyle(.secondary)
                    if let retry { Button("Retry",action:retry).buttonStyle(.link) }
                }.font(.callout)
            }
        }.frame(maxWidth:.infinity,alignment:turn.user ? .trailing : .leading)
    }
}

struct ThreadView: View {
    @ObservedObject var lib: Library
    @Stored private var follow = true
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing:27) {
                    ForEach(lib.chat.turns) { turn in
                        let last = turn.id == lib.chat.turns.last?.id
                        Message(turn:turn,author:lib.model.label,active:last && lib.phase == .generating,
                                retry:last && !lib.busy && lib.draft.isEmpty ? { lib.retry() } : nil)
                    }
                    Color.clear.frame(height:1).id("bottom")
                }.frame(maxWidth:720).padding(.horizontal,34).padding(.top,26)
                    .frame(maxWidth:.infinity)
            }
            .onScrollGeometryChange(for:Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 100
            } action: { _,near in follow = near }
            .onAppear { proxy.scrollTo("bottom",anchor:.bottom) }
            .onChange(of:lib.chat.turns.count) { _,_ in follow = true; proxy.scrollTo("bottom",anchor:.bottom) }
            .onChange(of:lib.chat.turns.last?.content) { _,_ in if follow { proxy.scrollTo("bottom",anchor:.bottom) } }
        }
    }
}

struct Composer: View {
    @ObservedObject var lib: Library
    @FocusState private var editing: Bool
    var body: some View {
        VStack(spacing:10) {
            if let warning = lib.saveIssue ?? lib.issue {
                HStack(alignment:.top) {
                    Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
                    Text(warning).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button { if lib.saveIssue != nil { lib.saveIssue = nil } else { lib.issue = nil } }
                        label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
                }.font(.callout)
            }
            HStack(alignment:.bottom,spacing:10) {
                TextField("Message \(lib.model.name)…",text:$lib.draft,axis:.vertical)
                    .lineLimit(1...8).textFieldStyle(.plain).font(.system(size:15))
                    .padding(.vertical,8).focused($editing).disabled(lib.phase == .loading)
                    .onSubmit { lib.send() }
                    .onKeyPress(keys:[.return]) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        lib.send()
                        return .handled
                    }
                if lib.phase == .generating || lib.phase == .loading {
                    Button { lib.unload() } label: {
                        Image(systemName:"stop.circle.fill").font(.system(size:31)).foregroundStyle(pine)
                    }.buttonStyle(.plain).accessibilityLabel("Stop and unload").help("Stop and unload  ⎋")
                } else {
                    Button { lib.send() } label: {
                        Image(systemName:"arrow.up.circle.fill").font(.system(size:31))
                            .foregroundStyle(lib.canSend ? pine : Color.secondary.opacity(0.35))
                    }.buttonStyle(.plain).disabled(!lib.canSend).accessibilityLabel("Send").help("Send  ↩")
                }
            }.padding(.leading,17).padding(.trailing,11).padding(.vertical,11)
                .background(paper,in:RoundedRectangle(cornerRadius:19))
                .overlay(RoundedRectangle(cornerRadius:19).stroke(editing ? pine.opacity(0.7) : line,lineWidth:1))
            HStack(spacing:5) {
                Image(systemName:"internaldrive")
                Text(lib.saveIssue == nil ? "Saved on this Mac" : "Check chat storage")
                Spacer()
                Text(lib.phase == .idle ? "Sending loads the model" : "Shift + Return for a new line")
            }.font(.system(size:11.5)).foregroundStyle(.secondary).padding(.horizontal,7)
        }.frame(maxWidth:720).padding(.horizontal,30).padding(.top,14).padding(.bottom,19)
            .onAppear { editing = true }.onChange(of:lib.focus) { _,_ in editing = true }
    }
}

struct ContentView: View {
    @ObservedObject var lib: Library
    var body: some View {
        HStack(spacing:0) {
            Sidebar(lib:lib)
            Divider()
            VStack(spacing:0) {
                Header(lib:lib)
                Divider()
                if lib.chat.turns.isEmpty { StartChat(lib:lib) }
                else { ThreadView(lib:lib).id(lib.chat.id) }
                Composer(lib:lib)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(paper)
        }.frame(minWidth:860,minHeight:560).tint(pine)
            .onExitCommand { if lib.phase == .generating || lib.phase == .loading { lib.unload() } }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in lib.unload() }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}

@main
struct LocalModelsApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var lib = Library()
    init() { signal(SIGPIPE,SIG_IGN) }
    var body: some Scene {
        Window("Local Models",id:"library") {
            ContentView(lib:lib)
                .onDisappear { lib.unload() }
        }.defaultSize(width:1060,height:730).windowResizability(.contentMinSize)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing:.newItem) {
                    Button("New Chat") { lib.newChat() }.keyboardShortcut("n").disabled(lib.busy)
                    Button("Show Models") { lib.tab = 0 }.keyboardShortcut("1")
                    Button("Show Chats") { lib.tab = 1 }.keyboardShortcut("2")
                    Divider()
                    Button("Unload Model") { lib.unload() }.keyboardShortcut("u",modifiers:[.command,.shift]).disabled(lib.phase == .idle)
                }
            }
    }
}
