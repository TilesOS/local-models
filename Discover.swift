import AppKit
import SwiftUI

/// What the Discover page knows. Kept for the session, so coming back to it is instant.
@MainActor
final class Discovery: ObservableObject {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }
    struct Shelf: Identifiable { let id: String; var items: [Listing] }

    @Published private(set) var shelves: [Shelf] = []
    @Published private(set) var results: [Listing] = []
    @Published private(set) var phase = Phase.idle
    @Published private(set) var support = Support()
    /// GGUF versions by repository. Only read when a row needs them.
    @Published private(set) var versions: [String:[Version]] = [:]
    @Published private(set) var starting: Set<String> = []
    @Published var problems: [String:String] = [:]
    @Published var query = ""
    @Published private(set) var shown = ""

    let machine = Machine.this
    private let hub = Hub()
    private var work: Task<Void,Never>?
    private var reading: Set<String> = []
    private var checked = false

    var searching: Bool { !shown.isEmpty }

    func open() { if phase == .idle || (shelves.isEmpty && !searching && phase != .loading) { refresh() } }

    /// Runs after a short pause in typing, or straight away from Return.
    func search(now: Bool = false) {
        work?.cancel()
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text != shown || phase != .ready else { return }
        if text.isEmpty { shown = ""; results = []; if shelves.isEmpty { refresh() } else { phase = .ready }; return }
        work = Task {
            if !now { try? await Task.sleep(for:.milliseconds(400)) }
            guard !Task.isCancelled else { return }
            phase = .loading
            await learn()
            do {
                let found = try await hub.search(text)
                guard !Task.isCancelled else { return }
                results = found
                shown = text
                phase = .ready
            } catch { fail(error) }
        }
    }
    func refresh() {
        work?.cancel()
        if !query.trimmingCharacters(in:.whitespaces).isEmpty { phase = .loading; search(now:true); return }
        phase = .loading
        work = Task {
            await learn()
            do {
                let hub = hub
                let found = try await withThrowingTaskGroup(of:(Int,[Repo]).self) { group in
                    for (i,name) in Publishers.trusted.enumerated() {
                        group.addTask { (i,try await hub.models(author:name,limit:i == 0 ? 100 : 60)) }
                    }
                    return try await group.reduce(into:[Int:[Repo]]()) { $0[$1.0] = $1.1 }
                }
                guard !Task.isCancelled else { return }
                shelves = Publishers.trusted.enumerated().map { Shelf(id:$1,items:Listing.group(found[$0] ?? [])) }.filter { !$0.items.isEmpty }
                phase = .ready
            } catch { fail(error) }
        }
    }
    private func fail(_ error: Error) {
        guard !Task.isCancelled else { return }
        phase = .failed(Hub.explain(error).text)
    }

    /// Asks the installed runtimes what they can open.
    private func learn() async {
        guard !checked else { return }
        let data: Data? = await withCheckedContinuation { done in runHelper("catalog.py",["support"]) { data,_ in done.resume(returning:data) } }
        guard let lists = data.flatMap({ (try? JSONSerialization.jsonObject(with:$0)) as? [String:[String]] }) else { return }
        support = Support(mlx:Set(lists["mlx"] ?? []),llama:Set(lists["llama"] ?? []),formats:Set(lists["formats"] ?? []))
        checked = true
    }

    func all(_ item: Listing) -> [Version] {
        (item.ready + item.unread.flatMap { versions[$0.id] ?? [] }).sorted { ($0.engine == .gguf ? 1 : 0,$0.size) < ($1.engine == .gguf ? 1 : 0,$1.size) }
    }
    func complete(_ item: Listing) -> Bool { item.unread.allSatisfy { versions[$0.id] != nil } }
    /// Most rows can name a version from the listing alone. The rest need their file list first.
    func suggestion(_ item: Listing) -> Version? {
        let pick = Version.suggested(all(item),support,machine)
        if let pick, machine.fit(pick.size) == .well, pick.engine == .mlx { return pick }
        return complete(item) ? pick : nil
    }
    func settled(_ item: Listing) -> Bool { complete(item) || suggestion(item) != nil }

    func read(_ item: Listing) async {
        for repo in item.unread where versions[repo.id] == nil && reading.insert(repo.id).inserted {
            defer { reading.remove(repo.id) }
            do {
                let files = try await hub.files(repo)
                var found = repo.gguf ? Version.gguf(repo,files) : []
                if repo.mlx, repo.size == nil {
                    let weights = Hub.weights(files)
                    if weights.contains(where:{ $0.path.hasSuffix(".safetensors") }) {
                        found.append(Version(repo:repo,engine:.mlx,label:"\(repo.bits ?? 16)-bit",bits:repo.bits ?? 16,size:weights.reduce(0) { $0 + $1.size }))
                    }
                }
                versions[repo.id] = found
                problems[item.id] = nil
            } catch {
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled { problems[item.id] = Hub.explain(error).text }
            }
        }
    }

    func download(_ version: Version,_ item: Listing,_ downloads: Downloads) {
        guard starting.insert(version.id).inserted else { return }
        downloads.support = support
        problems[item.id] = nil
        Task {
            defer { starting.remove(version.id) }
            do {
                let files = version.engine == .gguf ? version.files : Hub.weights(try await hub.files(version.repo))
                guard version.engine == .gguf || files.contains(where:{ $0.path == "config.json" }) else { throw HubError("This model’s files are incomplete on Hugging Face.") }
                downloads.start(Ticket(repo:version.repo.id,revision:version.repo.sha ?? "main",title:item.title,detail:version.title,
                                       engine:version.engine,files:files,version:version.id))
            } catch { problems[item.id] = Hub.explain(error).text }
        }
    }
}

// MARK: Page

struct Discover: View {
    @ObservedObject var lib: Library
    @ObservedObject var page: Discovery
    @FocusState private var editing: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) {
                header.padding(.bottom,20)
                switch page.phase {
                case .failed(let text): failure(text)
                case _ where page.phase != .ready && (page.searching ? page.results.isEmpty : page.shelves.isEmpty):
                    HStack(spacing:8) { ProgressView().controlSize(.small); Text("Looking on Hugging Face…").foregroundStyle(.secondary) }.padding(.vertical,20)
                default:
                    if page.searching { found } else { ForEach(page.shelves) { ShelfView(lib:lib,page:page,downloads:lib.downloads,shelf:$0) } }
                }
            }
            .frame(maxWidth:740,alignment:.leading).padding(.horizontal,32).padding(.top,24).padding(.bottom,40).frame(maxWidth:.infinity)
        }
        .background(Ink.canvas)
        .onAppear { page.open(); editing = true }
    }

    private var header: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(alignment:.firstTextBaseline) {
                VStack(alignment:.leading,spacing:4) {
                    Text("Discover models").font(.system(size:22,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    Text("Free downloads from Hugging Face, rated for this Mac’s \(page.machine.memory >> 30) GB of memory.").foregroundStyle(.secondary)
                }
                Spacer(minLength:12)
                Button("Add from This Mac…") { lib.sheet = .add }.fixedSize()
            }
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search by name, or paste a Hugging Face link",text:$page.query).textFieldStyle(.plain).focused($editing)
                    .onSubmit { page.search(now:true) }.onChange(of:page.query) { _,_ in page.search() }
                if page.phase == .loading, page.searching || !page.query.isEmpty { ProgressView().controlSize(.small) }
                if !page.query.isEmpty {
                    Button { page.query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Clear").accessibilityLabel("Clear search")
                }
            }
            .font(.system(size:14)).padding(.horizontal,13).frame(height:40)
            .background(Ink.field,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(editing ? Color.primary.opacity(0.28) : Ink.hairline,lineWidth:1))
        }
    }
    @ViewBuilder private var found: some View {
        if page.results.isEmpty {
            Text("No chat models match “\(page.shown)”. Try fewer words.").foregroundStyle(.secondary).padding(.vertical,20)
        } else {
            ForEach(page.results) { ModelCard(lib:lib,page:page,downloads:lib.downloads,item:$0,publisher:true) }
        }
    }
    private func failure(_ text: String) -> some View {
        HStack(spacing:10) {
            Label(text,systemImage:"exclamationmark.triangle").foregroundStyle(Ink.warning)
            Button("Try Again") { page.refresh() }
        }.padding(.vertical,16)
    }
}

private struct ShelfView: View {
    let lib: Library
    @ObservedObject var page: Discovery
    let downloads: Downloads
    let shelf: Discovery.Shelf
    @Stored private var open = false
    var body: some View {
        let few = shelf.id == Publishers.first ? 8 : 4
        VStack(alignment:.leading,spacing:0) {
            Text(shelf.id).font(.system(size:15,weight:.semibold)).padding(.top,14).padding(.bottom,4).accessibilityAddTraits(.isHeader)
            ForEach(open ? shelf.items : Array(shelf.items.prefix(few))) { ModelCard(lib:lib,page:page,downloads:downloads,item:$0,publisher:false) }
            if !open, shelf.items.count > few {
                Button("Show \(shelf.items.count - few) more") { open = true }.buttonStyle(QuietButton()).padding(.leading,-6).padding(.vertical,8)
            }
        }.padding(.bottom,14)
    }
}

private struct ModelCard: View {
    let lib: Library
    @ObservedObject var page: Discovery
    @ObservedObject var downloads: Downloads
    let item: Listing
    let publisher: Bool
    @Stored private var open = false

    private var details: String {
        var parts = publisher ? [item.author] : []
        parts.append("\(item.downloads.formatted(.number.notation(.compactName))) downloads")
        if let date = item.updated { parts.append(date.formatted(.dateTime.month(.abbreviated).year())) }
        return parts.joined(separator:" · ")
    }
    var body: some View {
        // One on its way or already here comes before the one we'd suggest.
        let all = page.all(item)
        let pick = all.first { downloads.item($0.id)?.unfinished == true } ?? all.first { lib.owned($0) != nil } ?? page.suggestion(item)
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:14) {
                VStack(alignment:.leading,spacing:3) {
                    Text(item.title).font(.system(size:14,weight:.medium)).lineLimit(1).truncationMode(.middle).help(item.title)
                    Text(details).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                }.layoutPriority(1)
                Spacer(minLength:8)
                if let pick { VersionAction(lib:lib,page:page,downloads:downloads,item:item,version:pick) }
                else if page.settled(item) { Text(verdict).font(.system(size:12.5)).foregroundStyle(.secondary) }
                else if page.problems[item.id] == nil { ProgressView().controlSize(.small) }
                Button { withAnimation(.easeOut(duration:0.16)) { open.toggle() } } label: {
                    Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width:14,height:16)
                }.buttonStyle(QuietButton()).help(open ? "Hide versions" : "All versions")
                    .accessibilityLabel(open ? "Hide versions of \(item.title)" : "All versions of \(item.title)")
            }.frame(minHeight:54)
            if let problem = page.problems[item.id] {
                HStack {
                    Text(problem).foregroundStyle(Ink.warning).fixedSize(horizontal:false,vertical:true)
                    if !page.complete(item) { Button("Try Again") { page.problems[item.id] = nil; Task { await page.read(item) } }.buttonStyle(QuietButton()) }
                }.font(.system(size:12)).padding(.bottom,8)
            }
            if open { versions(pick).transition(.opacity) }
            Rectangle().fill(Ink.hairline).frame(height:1)
        }
        .task(id:open) { if open || !page.settled(item) { await page.read(item) } }
    }
    /// Why nothing is suggested.
    private var verdict: String {
        let all = page.all(item), usable = all.filter { $0.problem(page.support) == nil }
        if all.isEmpty { return "No usable files" }
        return usable.isEmpty ? all[0].problem(page.support) ?? "" : Fit.large.title
    }
    private func versions(_ pick: Version?) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ForEach(page.all(item)) { version in
                HStack(spacing:14) {
                    Text(version.title).lineLimit(1).truncationMode(.middle).help(version.files.first?.path ?? version.repo.id)
                    if version == page.suggestion(item) { Text("Suggested").foregroundStyle(Ink.accent) }
                    Spacer(minLength:8)
                    VersionAction(lib:lib,page:page,downloads:downloads,item:item,version:version,small:true)
                }.font(.system(size:12.5)).frame(minHeight:34)
            }
            if !page.complete(item), page.problems[item.id] == nil {
                HStack(spacing:8) { ProgressView().controlSize(.mini); Text("Reading the GGUF versions…").foregroundStyle(.secondary) }.font(.system(size:12)).frame(minHeight:30)
            }
            if let repo = pick?.repo ?? item.repos.first {
                Button { NSWorkspace.shared.open(repo.page) } label: { Label("Read about it on Hugging Face",systemImage:"arrow.up.right").labelStyle(TrailingIcon()) }
                    .buttonStyle(QuietButton()).padding(.leading,-6).help(repo.page.absoluteString)
            }
        }.padding(.leading,16).padding(.bottom,12)
    }
}

private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing:4) { configuration.title; configuration.icon.font(.system(size:9,weight:.semibold)) }
    }
}

/// Fit, size and the one thing to do next for a version.
private struct VersionAction: View {
    let lib: Library
    @ObservedObject var page: Discovery
    @ObservedObject var downloads: Downloads
    let item: Listing
    let version: Version
    var small = false
    var body: some View {
        let mine = lib.owned(version), fit = page.machine.fit(version.size), problem = version.problem(page.support)
        HStack(spacing:12) {
            VStack(alignment:.trailing,spacing:3) {
                if problem == nil { FitLabel(fit:fit) }
                if !small { Text("\(version.title) · \(Disk.text(version.size))").font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1) }
            }.fixedSize()
            if small { Text(Disk.text(version.size)).foregroundStyle(.secondary).monospacedDigit().frame(width:66,alignment:.trailing) }
            Group {
                if let mine { Button("Chat") { lib.choose(mine) }.help("Start a chat with it") }
                else if let download = downloads.item(version.id), download.unfinished { DownloadButton(download:download,downloads:downloads) }
                else if let problem {
                    if version.repo.gated { Button("Open Page") { NSWorkspace.shared.open(version.repo.page) }.help(problem) }
                    else { Text(problem).font(.system(size:12)).foregroundStyle(.secondary).help("The runtimes on this Mac can’t open it") }
                }
                else if page.starting.contains(version.id) { ProgressView().controlSize(.small) }
                else {
                    Button("Download") { page.download(version,item,downloads) }
                        .help(fit == .large ? "Needs about \(Disk.text(page.machine.need(version.size))) of memory, more than this Mac can give it" : "Download \(Disk.text(version.size))")
                        .accessibilityLabel("Download \(item.title) \(version.title)")
                }
            }.controlSize(small ? .small : .regular).frame(width:problem == nil || mine != nil ? 84 : nil,alignment:.trailing)
        }
    }
}

private struct FitLabel: View {
    let fit: Fit
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:["checkmark.circle","gauge.with.dots.needle.67percent","xmark.circle"][fit.rawValue]).font(.system(size:11))
            Text(fit.title)
        }
        .font(.system(size:12,weight:.medium)).foregroundStyle([Ink.accent,Ink.warning,Color.secondary][fit.rawValue])
        .help(["Leaves plenty of memory for your other apps","It should load, but close other large apps first","Needs more memory than this Mac can give a model"][fit.rawValue])
    }
}

/// The state of a download, beside its model on the page.
private struct DownloadButton: View {
    @ObservedObject var download: Download
    let downloads: Downloads
    var body: some View {
        switch download.state {
        case .paused,.failed: Button("Resume") { downloads.resume(download) }
        case .waiting: Button("Waiting") { downloads.pause(download) }.help("Starts when the current download finishes. Click to pause.")
        case .checking: Text("Checking…").foregroundStyle(.secondary)
        default: Button { downloads.pause(download) } label: { Text("\(Int(download.fraction*100))%").monospacedDigit().frame(minWidth:44) }.help("Click to pause").accessibilityLabel("Pause, \(Int(download.fraction*100)) percent done")
        }
    }
}

// MARK: Sidebar

struct DownloadList: View {
    let lib: Library
    @ObservedObject var downloads: Downloads
    var body: some View {
        if !downloads.list.isEmpty {
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(downloads.list) { DownloadRow(lib:lib,downloads:downloads,download:$0) }
                }.padding(.horizontal,18).padding(.vertical,12)
            }.frame(maxHeight:230).fixedSize(horizontal:false,vertical:true).scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct DownloadRow: View {
    let lib: Library
    let downloads: Downloads
    @ObservedObject var download: Download
    @Stored private var asking = false
    private var ready: String? { if case .ready(let id) = download.state { id } else { nil } }
    private var failed: Bool { if case .failed = download.state { true } else { false } }
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:2) {
                Text(download.ticket.title).lineLimit(1).truncationMode(.middle).help(download.ticket.title + " " + download.ticket.detail)
                Spacer(minLength:4)
                if let ready { Button("Chat") { lib.choose(lib.named(ready)); downloads.remove(download) }.buttonStyle(QuietButton()) }
                else if download.active || download.state == .waiting {
                    icon("pause.fill","Pause") { downloads.pause(download) }
                } else { icon(failed ? "arrow.clockwise" : "play.fill",failed ? "Try again" : "Resume") { downloads.resume(download) } }
                icon("xmark",ready == nil ? "Cancel download" : "Hide") {
                    if ready == nil, download.bytes > 0 { asking = true } else { downloads.remove(download) }
                }
            }
            if ready == nil, !failed {
                ProgressView(value:download.fraction).progressViewStyle(.linear).controlSize(.small).tint(download.active ? Ink.accent : Color.secondary)
                    .accessibilityLabel("Download progress")
            }
            Text(download.summary).font(.system(size:11)).monospacedDigit().foregroundStyle(failed || download.trouble != nil ? Ink.warning : Color.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
        .alert("Cancel this download?",isPresented:$asking) {
            Button("Keep Downloading",role:.cancel) {}
            Button("Cancel Download",role:.destructive) { downloads.remove(download) }
        } message: { Text("The \(Disk.text(download.bytes)) of \(download.ticket.title) that already arrived will be deleted. Pause it instead to finish later.") }
    }
    private func icon(_ symbol: String,_ name: String,_ action: @escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:symbol).font(.system(size:10,weight:.semibold)).frame(width:12,height:12) }
            .buttonStyle(QuietButton()).help(name).accessibilityLabel("\(name), \(download.ticket.title)")
    }
}
