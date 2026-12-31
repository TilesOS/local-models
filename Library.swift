import AppKit
import SwiftUI

enum Phase { case idle, loading, ready, generating, halting, stopping }

/// The reply being written. Kept apart from the chats so each token redraws one message, not the window.
@MainActor
final class Reply: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var thoughts = ""
    @Published private(set) var revision = 0
    @Published var tokens = 0
    @Published var tps: Double?
    @Published var prefill: Double?
    private(set) var thoughtSeconds: Double?
    private var waiting: (text:String,thoughts:String) = ("","")
    private var scheduled = false
    private var thinkingSince: Date?

    func reset() {
        text = ""; thoughts = ""; waiting = ("",""); tokens = 0; tps = nil; prefill = nil
        thoughtSeconds = nil; thinkingSince = nil
    }
    func add(_ piece: String,thought: Bool) {
        if thought {
            if thinkingSince == nil { thinkingSince = Date() }
            waiting.thoughts += piece
        } else {
            endThinking()
            waiting.text += piece
        }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { self.flush() }
    }
    func flush() {
        scheduled = false
        guard !waiting.text.isEmpty || !waiting.thoughts.isEmpty else { return }
        if !waiting.thoughts.isEmpty { thoughts += waiting.thoughts }
        if !waiting.text.isEmpty { text += waiting.text }
        waiting = ("","")
        prefill = nil
        revision += 1
    }
    func endThinking() {
        if let since = thinkingSince, thoughtSeconds == nil { thoughtSeconds = Date().timeIntervalSince(since) }
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var models: [Model] = []
    @Published private(set) var chats: [Chat] = []
    /// The chat on screen. Nil is a new chat.
    @Published private(set) var current: UUID?
    /// The model for the chat on screen, which may differ from the one in memory.
    @Published private(set) var model: Model
    @Published private(set) var options: Options
    @Published private(set) var loaded: Model?
    @Published private(set) var phase = Phase.idle
    /// The chat being answered.
    @Published private(set) var running: UUID?
    @Published private(set) var memory: Int64 = 0
    @Published private(set) var speeds: [String:Double]
    /// Stays the same until another new chat starts.
    @Published private(set) var greeting = Greeting.next()
    @Published var draft = ""
    @Published var issue: String?
    @Published var focus = 0
    @Published var sheet: Sheet?
    @Published var picking = false
    @Published var renaming: Chat?
    @Published var deleting: Chat?
    var openChat: Chat? { chats.first { $0.id == current } }
    /// Shows Discover in place of the chat.
    @Published var discovering = false
    let reply = Reply()
    let downloads = Downloads()
    let discovery = Discovery()
    let files: ChatFiles

    enum Sheet: String, Identifiable { case settings, runtimes, add; var id: String { rawValue } }

    private var worker: Worker?
    private var loadedKey: [String] = []
    private var next: Model?
    private var project: URL?
    private var number = 0
    private var drafts: [UUID?:String] = [:]
    private var lastSave = Date.distantPast

    var chat: Chat? { current.flatMap { id in chats.first { $0.id == id } } }
    var replying: Bool { running != nil && running == current }
    var canSend: Bool { running == nil && model.installed && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var modelIsLoaded: Bool { loaded?.id == model.id && (phase == .ready || phase == .generating || phase == .halting) }

    init(folder: URL = Locations.support.appendingPathComponent("Chats"),builtin: Data? = nil) {
        let data = builtin ?? (try? Data(contentsOf:Locations.resources.appendingPathComponent("models.json"))) ?? Data()
        let list = Catalog.load(builtin:data,added:Catalog.readAdded())
        let last = UserDefaults.standard.string(forKey:"lastModel")
        let first = list.first { $0.id == last } ?? list.first ?? .missing("none")
        models = list
        model = first
        options = Options.read(first)
        speeds = UserDefaults.standard.dictionary(forKey:"speeds") as? [String:Double] ?? [:]
        files = ChatFiles(directory:folder)
        do {
            let (history,skipped) = try files.load()
            chats = history
            if skipped > 0 { issue = "Couldn’t open \(skipped) saved \(skipped == 1 ? "chat" : "chats"). The files are unchanged." }
        } catch { issue = "Can’t open the chat folder. \(error.localizedDescription)" }
        downloads.finished = { [weak self] place in await self?.receive(place) ?? .failure(HubError("The app is closing.")) }
    }

    func named(_ id: String) -> Model { models.first { $0.id == id } ?? .missing(id) }

    // MARK: Chats

    private func show(_ id: UUID?,_ next: Model) {
        if id == nil && current != nil { greeting = Greeting.next(after:greeting) }
        drafts[current] = draft
        current = id
        draft = drafts[id] ?? ""
        model = next
        options = Options.read(next)
        issue = nil
        focus += 1
        discovering = false
        if next.installed { UserDefaults.standard.set(next.id,forKey:"lastModel") }
    }
    func open(_ id: UUID) {
        discovering = false
        guard id != current, let chat = chats.first(where:{ $0.id == id }) else { return }
        show(id,named(chat.model))
    }
    func newChat() { show(nil,model.installed ? model : models.first ?? model) }
    /// A chat keeps its model, so picking another one starts a new chat. Text you were typing comes along.
    func choose(_ item: Model) {
        discovering = false
        guard item.id != model.id else { focus += 1; return }
        let text = draft
        if current != nil { draft = "" }
        show(nil,item)
        if !text.isEmpty { draft = text }
    }
    func rename(_ id: UUID,_ name: String) {
        guard let i = chats.firstIndex(where:{ $0.id == id }) else { return }
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        chats[i].name = name.isEmpty ? nil : name
        persist(chats[i])
    }
    func remove(_ id: UUID) {
        guard id != running, let item = chats.first(where:{ $0.id == id }) else { return }
        do {
            try saving.sync { try files.trash(item) }
            chats.removeAll { $0.id == id }
            if current == id { draft = ""; newChat() }
            drafts[id] = nil
        } catch { issue = "Couldn’t move the chat to Trash. \(error.localizedDescription)" }
    }
    private let saving = DispatchQueue(label:"local.models.saving",qos:.utility)
    private func persist(_ chat: Chat) {
        // Waits for a save already under way, so the newer version always lands last.
        do { try saving.sync { try files.save(chat) }; lastSave = Date() }
        catch { issue = "Couldn’t save this chat. \(error.localizedDescription)" }
    }

    // MARK: Replies

    func send() {
        guard canSend else { return }
        var item = chat ?? Chat(model:model.id)
        item.turns += [Turn(role:"user",content:draft.trimmingCharacters(in:.whitespacesAndNewlines)),
                       Turn(role:"assistant",content:"",partial:true)]
        draft = ""
        drafts[item.id] = nil
        begin(item)
    }
    /// Answer the last question again.
    func retry() {
        guard running == nil, model.installed, var item = chat, item.turns.count >= 2 else { return }
        item.turns[item.turns.count-1] = Turn(role:"assistant",content:"",partial:true)
        begin(item)
    }
    private func begin(_ chat: Chat) {
        var item = chat
        item.date = Date()
        chats.removeAll { $0.id == item.id }
        chats.insert(item,at:0)
        current = item.id
        running = item.id
        issue = nil
        reply.reset()
        persist(item)
        let wanted = named(item.model)
        if phase == .ready, loaded?.id == wanted.id, loadedKey == Options.read(wanted).loadKey(wanted.family) { dispatch() }
        else if phase != .loading || loaded?.id != wanted.id { bring(wanted) }
    }
    private func dispatch() {
        guard let worker, let item = chats.first(where:{ $0.id == running }) else { return }
        let settings = Options.read(named(item.model))
        number += 1
        phase = .generating
        lastSave = Date()
        do { try worker.ask(number,item.messages(system:settings.system),settings) }
        catch { finish("failed",note:error.localizedDescription); phase = .ready }
    }
    /// Stop the reply. The model stays in memory.
    func stop() {
        guard running != nil else { return }
        switch phase {
        case .generating:
            phase = .halting
            worker?.cancel(number)
            let asked = number
            DispatchQueue.main.asyncAfter(deadline:.now()+10) { [weak self] in
                guard let self, self.phase == .halting, self.number == asked else { return }
                self.issue = "\(self.loaded?.title ?? "The model") is still finishing. Unload it to stop right away."
            }
        case .halting: break
        default: unload()
        }
    }
    private func finish(_ outcome: String?,note: String? = nil,stats: Stats? = nil) {
        reply.flush()
        reply.endThinking()
        if let i = commit() {
            let last = chats[i].turns.count-1
            chats[i].turns[last].partial = outcome != nil
            chats[i].turns[last].outcome = outcome
            chats[i].turns[last].note = note
            chats[i].turns[last].stats = stats
            persist(chats[i])
        }
        running = nil
        reply.reset()
        focus += 1
    }
    @discardableResult private func commit() -> Int? {
        guard let i = chats.firstIndex(where:{ $0.id == running }), !chats[i].turns.isEmpty else { return nil }
        chats[i] = answered(chats[i])
        return i
    }
    private func answered(_ chat: Chat) -> Chat {
        var item = chat
        let last = item.turns.count-1
        item.turns[last].content = reply.text
        item.turns[last].thoughts = reply.thoughts.isEmpty ? nil : reply.thoughts
        item.turns[last].thoughtSeconds = reply.thoughtSeconds
        return item
    }
    /// Saves the reply so far in the background. The chat list only changes when the reply ends, so the window isn't redrawn.
    private func keepDraft() {
        lastSave = Date()
        guard let chat = chats.first(where:{ $0.id == running }), !chat.turns.isEmpty else { return }
        let item = answered(chat)
        saving.async { [weak self,files] in
            do { try files.save(item) }
            catch { DispatchQueue.main.async { self?.issue = "Couldn’t save this chat. \(error.localizedDescription)" } }
        }
    }

    // MARK: Model in memory

    func load() { if running == nil { issue = nil; bring(model) } }
    private func bring(_ item: Model) {
        if worker == nil { launch(item) }
        else { next = item; if phase != .stopping { endWorker() } }
    }
    private func launch(_ item: Model) {
        let settings = Options.read(item)
        phase = .loading
        loaded = item
        loadedKey = settings.loadKey(item.family)
        memory = 0
        do {
            worker = try Worker(item,options:settings,receive:{ [weak self] in self?.receive($0) },ended:{ [weak self] in self?.exited($0) })
        } catch {
            phase = .idle
            loaded = nil
            fail("Can’t start the runtime in Documents/Agents. \(error.localizedDescription)")
        }
    }
    private func endWorker() { phase = .stopping; worker?.stop() }
    func unload() {
        next = nil
        project = nil
        if running != nil { finish("stopped") }
        if worker != nil, phase != .stopping { endWorker() }
    }
    private func fail(_ message: String) {
        project = nil
        if running != nil { finish("failed",note:message) } else { issue = message }
    }
    private func exited(_ status: Int32) {
        let expected = phase == .stopping
        worker = nil
        loaded = nil
        memory = 0
        phase = .idle
        if let item = next { next = nil; launch(item) }
        else if !expected { fail("The runtime ended unexpectedly (\(status)). Send again to reload the model.") }
    }
    private func receive(_ e: WorkerEvent) {
        guard phase != .stopping else { return }
        switch e.kind {
        case "ready":
            phase = .ready
            if running != nil { dispatch() }
            else if let folder = project { project = nil; launchPi(folder) }
        case "memory": memory = e.bytes ?? 0
        case "delta" where running != nil, "thought" where running != nil:
            reply.add(e.text,thought:e.kind == "thought")
            if Date().timeIntervalSince(lastSave) > 2 { keepDraft() }
        case "progress" where running != nil:
            if let p = e.prefill { reply.prefill = p }
            if let t = e.tokens { reply.tokens = t; reply.tps = e.tps }
        case "done" where running != nil:
            let stopped = e.stats?.reason == "cancelled"
            if !stopped, let speed = e.stats?.tps, let id = loaded?.id, (e.stats?.output ?? 0) > 15 {
                speeds[id] = speed
                UserDefaults.standard.set(speeds,forKey:"speeds")
            }
            phase = .ready
            finish(stopped ? "stopped" : nil,
                   note:e.stats?.reason == "length" ? "Reached the maximum reply length. Ask the model to continue, or raise the limit in its settings." : nil,
                   stats:e.stats)
        case "error": phase = .ready; fail(e.text)
        case "fatal": fail(e.text); phase = .stopping
        default: break
        }
    }

    // MARK: Settings and list

    func apply(_ values: Options) {
        values.write(for:model)
        options = values
        if needsReload(values) { unload() }
    }
    func needsReload(_ values: Options) -> Bool { loaded?.id == model.id && loadedKey != values.loadKey(model.family) }
    func setThinking(_ on: Bool) { options.thinking = on; options.write(for:model) }

    /// The model on the list that this Hugging Face version would give you.
    func owned(_ version: Version) -> Model? {
        if version.engine == .mlx { return models.first { $0.family == .mlx && $0.path.hasSuffix("MLX/" + version.repo.id) } }
        guard let file = version.files.first else { return nil }
        let place = Locations.models.appendingPathComponent("GGUF").appendingPathComponent(version.repo.id).appendingPathComponent(file.path)
        return models.first { $0.path == place.path } ?? models.first { item in
            item.family == .llama && item.added != true && Disk.size(item.folder.appendingPathComponent(file.path)) == file.size
        }
    }
    /// Checks a finished download and puts it on the list, without leaving the chat on screen.
    private func receive(_ place: URL) async -> Result<String,HubError> {
        let data: Data? = await withCheckedContinuation { done in runHelper("catalog.py",["inspect",place.path]) { data,_ in done.resume(returning:data) } }
        let answer = data.flatMap { (try? JSONSerialization.jsonObject(with:$0)) as? [String:Any] }
        guard let entry = (answer?["models"] as? [[String:Any]])?.first, let id = entry["id"] as? String else {
            let reason = answer?["error"] as? String ?? "The model checker didn’t start."
            return .failure(HubError("Downloaded, but it can’t be used. \(reason) The files are in \(place.deletingLastPathComponent().path)."))
        }
        add(entry,choosing:false)
        return models.contains { $0.id == id } ? .success(id) : .failure(HubError("Downloaded, but it couldn’t be added to the model list."))
    }

    func add(_ entry: [String:Any],choosing: Bool = true) {
        guard let id = entry["id"] as? String else { return }
        var entries = Catalog.readAdded()
        entries.removeAll { $0["id"] as? String == id }
        entries.append(entry)
        saveList(entries)
        if choosing, let item = models.first(where:{ $0.id == id }), model.id != id { choose(item) }
    }
    func forget(_ item: Model) {
        guard item.added == true, loaded?.id != item.id else { return }
        saveList(Catalog.readAdded().filter { $0["id"] as? String != item.id })
        if model.id == item.id {
            if current == nil, let first = models.first { choose(first) } else { model = .missing(item.id) }
        }
    }
    private func saveList(_ entries: [[String:Any]]) {
        do { try Catalog.writeAdded(entries) }
        catch { issue = "Couldn’t save the model list. \(error.localizedDescription)"; return }
        let data = (try? Data(contentsOf:Locations.resources.appendingPathComponent("models.json"))) ?? Data()
        models = Catalog.load(builtin:data,added:entries)
    }

    // MARK: Pi

    func chooseProject() {
        guard running == nil, model.pi == true else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a folder where Pi can read files, edit code and run commands. Keep this model loaded while using Pi."
        panel.prompt = "Open Pi"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if phase == .ready, loaded?.id == model.id { launchPi(folder) }
        else { project = folder; if !(phase == .loading && loaded?.id == model.id) { bring(model) } }
    }
    private func launchPi(_ folder: URL) {
        guard let item = loaded else { return }
        let settings = Options.read(item)
        func quote(_ str: String) -> String { "'" + str.replacingOccurrences(of:"'",with:"'\\''") + "'" }
        let tool = Locations.resources.appendingPathComponent("pi")
        var environment = "export FLINT_RUNTIME=" + quote(settings.profile) + "\n"
        if item.family == .rec && settings.version != "original" {
            environment += "export LOCAL_REC_VERSION=" + quote(settings.version) + "\n"
        }
        let script = "#!/bin/bash\nset -eu\ncd -- " + quote(folder.path) + "\n" + environment + "exec " + quote(tool.path) + " " + quote(item.id) + "\n"
        let file = Locations.support.appendingPathComponent("Pi-\(UUID().uuidString).command")
        do {
            try Data(script.utf8).write(to:file,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
            let terminal = URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file],withApplicationAt:terminal,configuration:.init()) { _,error in
                DispatchQueue.main.async {
                    if let error { self.issue = error.localizedDescription }
                    DispatchQueue.main.asyncAfter(deadline:.now()+60) { try? FileManager.default.removeItem(at:file) }
                }
            }
        } catch { issue = "Can’t launch Pi. \(error.localizedDescription)" }
    }
}
