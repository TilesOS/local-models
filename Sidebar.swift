import AppKit
import SwiftUI

struct Sidebar: View {
    @ObservedObject var lib: Library
    @Stored private var search = ""

    private var results: [Chat] {
        guard !search.isEmpty else { return lib.chats }
        return lib.chats.filter { c in
            c.title.localizedCaseInsensitiveContains(search) || c.turns.contains { $0.content.localizedCaseInsensitiveContains(search) }
        }
    }
    private var selection: Binding<UUID?> { Binding(get:{ lib.discovering ? nil : lib.current },set:{ if let id = $0 { lib.open(id) } }) }

    var body: some View {
        List(selection:selection) {
            ForEach(grouped(results),id:\.title) { group in
                Section(group.title) {
                    ForEach(group.chats) { chat in row(chat).tag(chat.id) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if results.isEmpty {
                Text(search.isEmpty ? "Your chats will appear here." : "No chats match “\(search)”.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(24)
            }
        }
        .searchable(text:$search,placement:.sidebar,prompt:"Search chats")
        .safeAreaInset(edge:.top,spacing:0) {
            SidebarButton(title:"New chat",symbol:"square.and.pencil",shortcut:"⌘N") { lib.newChat() }
                .padding(.horizontal,10).padding(.vertical,6)
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
            VStack(spacing:0) {
                DownloadList(lib:lib,downloads:lib.downloads)
                Divider()
                VStack(spacing:0) {
                    SidebarButton(title:"Discover models",symbol:"square.and.arrow.down",shortcut:"⇧⌘D",selected:lib.discovering) { lib.discovering = true }
                    SidebarButton(title:"Runtimes",symbol:"shippingbox") { lib.sheet = .runtimes }
                }.padding(.horizontal,10).padding(.vertical,8)
            }
        }
    }

    private func row(_ chat: Chat) -> some View {
        HStack(spacing:6) {
            Text(chat.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength:0)
            if chat.id == lib.running { ProgressView().controlSize(.mini).accessibilityLabel("Replying") }
        }
        .padding(.vertical,3)
        .help("\(chat.title)\n\(lib.named(chat.model).title) · \(chat.date.formatted(date:.abbreviated,time:.shortened))")
        .contextMenu {
            Button("Rename…") { lib.renaming = chat }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([lib.files.file(chat.id)]) }
            Divider()
            Button("Move to Trash…",role:.destructive) { lib.deleting = chat }.disabled(chat.id == lib.running)
        }
        .swipeActions { Button("Trash",role:.destructive) { lib.deleting = chat }.disabled(chat.id == lib.running) }
    }
}

/// Shared by the sidebar, the File menu and the toolbar, and shown even when the sidebar is hidden.
struct ChatAlerts: ViewModifier {
    @ObservedObject var lib: Library
    @Stored private var name = ""
    func body(content: Content) -> some View {
        content
        .alert("Move this chat to Trash?",isPresented:Binding(get:{ lib.deleting != nil },set:{ if !$0 { lib.deleting = nil } }),presenting:lib.deleting) { chat in
            Button("Cancel",role:.cancel) {}
            Button("Move to Trash",role:.destructive) { lib.remove(chat.id) }
        } message: { Text($0.title) }
        .alert("Rename chat",isPresented:Binding(get:{ lib.renaming != nil },set:{ if !$0 { lib.renaming = nil } }),presenting:lib.renaming) { chat in
            TextField("Name",text:$name)
            Button("Cancel",role:.cancel) {}
            Button("Rename") { lib.rename(chat.id,name) }
        }
        .onChange(of:lib.renaming?.id) { _,_ in if let chat = lib.renaming { name = chat.title } }
    }
}

private struct SidebarButton: View {
    let title, symbol: String
    var shortcut: String? = nil
    var selected = false
    let action: () -> Void
    @Stored private var over = false
    var body: some View {
        Button(action:action) {
            HStack(spacing:8) {
                Image(systemName:symbol).frame(width:18).foregroundStyle(.secondary)
                Text(title)
                Spacer(minLength:0)
                if let shortcut, over { Text(shortcut).font(.system(size:11)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal,8).frame(height:30).contentShape(Rectangle())
            .background(Color.primary.opacity(selected ? 0.1 : over ? 0.07 : 0),in:RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain).onHover { over = $0 }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Model picker

struct ModelPicker: View {
    @ObservedObject var lib: Library
    var body: some View {
        Button { lib.picking.toggle() } label: {
            HStack(spacing:6) {
                Text(lib.model.name).font(.system(size:14,weight:.semibold)).foregroundStyle(Color(nsColor:.labelColor))
                Text(lib.model.variant).font(.system(size:13)).foregroundStyle(Color(nsColor:.secondaryLabelColor))
                Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
            }.lineLimit(1).padding(.horizontal,6).contentShape(Rectangle())
        }
        .help("Choose a model  ⇧⌘M").accessibilityLabel("Model: \(lib.model.title)")
        .popover(isPresented:$lib.picking,arrowEdge:.bottom) { ModelList(lib:lib) }
    }
}

private struct ModelList: View {
    @ObservedObject var lib: Library
    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(spacing:1) {
                    ForEach(lib.models) { item in
                        ModelRow(item:item,selected:item.id == lib.model.id,loaded:item.id == lib.loaded?.id,speed:lib.speeds[item.id]) {
                            lib.picking = false
                            lib.choose(item)
                        }
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.open(item.folder) }
                            if item.added == true {
                                Button("Remove from List") { lib.forget(item) }.disabled(item.id == lib.loaded?.id)
                            }
                        }
                    }
                }.padding(6)
            }.frame(maxHeight:470).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Text(lib.current == nil ? "The model loads when you send." : "Choosing another model starts a new chat.")
                    .font(.system(size:11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("Discover models…") { lib.picking = false; lib.discovering = true }.buttonStyle(QuietButton())
            }.padding(.leading,16).padding(.trailing,8).padding(.vertical,7)
        }.frame(width:390)
    }
}

private struct ModelRow: View {
    let item: Model
    let selected, loaded: Bool
    let speed: Double?
    let action: () -> Void
    @Stored private var over = false
    var body: some View {
        Button(action:action) {
            HStack(spacing:10) {
                Image(systemName:"checkmark").font(.system(size:11,weight:.bold)).foregroundStyle(Ink.accent).opacity(selected ? 1 : 0).frame(width:12)
                VStack(alignment:.leading,spacing:2) {
                    HStack(spacing:6) {
                        Text(item.name).font(.system(size:13.5,weight:.medium))
                        if loaded { Text("In memory").font(.system(size:11,weight:.medium)).foregroundStyle(Ink.accent) }
                    }
                    Text(item.variant + " · " + item.engine).font(.system(size:11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength:8)
                VStack(alignment:.trailing,spacing:2) {
                    Text(item.size)
                    if let speed { Text("\(Int(speed.rounded())) tok/s") }
                }.font(.system(size:11.5)).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal,10).padding(.vertical,7).contentShape(Rectangle())
            .background(Color.primary.opacity(over ? 0.08 : 0),in:RoundedRectangle(cornerRadius:8))
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .help(speed == nil ? item.detail : "\(item.detail)\nSpeed is from its last reply")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Memory

/// What's in memory, how much it holds, and one click to let it go.
struct MemoryStatus: View {
    @ObservedObject var lib: Library
    private var title: String {
        let name = lib.loaded.map { $0.id == lib.model.id ? "" : $0.title + "  " } ?? ""
        switch lib.phase {
        case .idle: return "Not loaded"
        case .loading: return name + "Loading…"
        case .stopping: return name + "Unloading…"
        case .halting: return name + "Stopping…"
        case .ready, .generating: return name + (lib.memory > 0 ? size(lib.memory) : "In memory")
        }
    }
    private func size(_ bytes: Int64) -> String { String(format:"%.1f GB",Double(bytes)/1_073_741_824) }
    var body: some View {
        HStack(spacing:8) {
            HStack(spacing:6) {
                if lib.phase == .loading || lib.phase == .stopping { ProgressView().controlSize(.mini) }
                else { Circle().fill(lib.phase == .idle ? Color.secondary.opacity(0.5) : Ink.accent).frame(width:7,height:7) }
                Text(title).monospacedDigit().lineLimit(1)
            }
            .font(.system(size:12)).foregroundStyle(.secondary)
            .help(lib.phase == .idle ? "No model is using memory" :
                  "\(lib.loaded?.title ?? "") is using \(size(lib.memory)) of this Mac’s \(size(Int64(ProcessInfo.processInfo.physicalMemory)))")
            if lib.phase == .idle {
                Button("Load") { lib.load() }.disabled(!lib.model.installed).help("Load \(lib.model.title) into memory now")
            } else {
                Button(lib.phase == .loading ? "Cancel" : "Unload") { lib.unload() }.disabled(lib.phase == .stopping)
                    .help("Release the model’s memory, including any Pi connection  ⇧⌘U")
            }
        }.padding(.horizontal,8).fixedSize()
    }
}
