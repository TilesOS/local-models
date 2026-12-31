import AppKit
import SwiftUI

struct Model: Codable, Identifiable {
    let id, name, engine, variant, path, size, detail: String
    let pi: Bool?
    let port: Int?
    var label: String { id.hasPrefix("qwen") && id != "qwen4" ? "\(name) · \(variant.suffix(5))" : name }
    var folder: URL { Locations.agents.appendingPathComponent(path) }
}

enum Locations {
    static let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Agents")
    static let runtime = agents.appendingPathComponent("Local Models/runtime/app-omlx-mac26-arm64@36/bin/python")
    static let resources = Bundle.main.resourceURL!
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Local Models")
}

struct Turn: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String
    var content: String
    var partial = false
    var user: Bool { role == "user" }
}

struct Chat: Identifiable, Codable {
    var id = UUID()
    var model: String
    var date = Date()
    var turns: [Turn] = []
    var title: String { String((turns.first?.content ?? "New chat").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(80)) }
}

struct ChatFiles {
    let directory: URL

    func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    func load() throws -> ([Chat], Int) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let urls = try FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil)
        var chats: [Chat] = []
        var unreadable = 0
        for url in urls where url.pathExtension == "json" {
            if var chat = try? JSONDecoder().decode(Chat.self,from: Data(contentsOf:url)),
               chat.id.uuidString == url.deletingPathExtension().lastPathComponent {
                if chat.turns.last?.user == true {
                    chat.turns.append(Turn(role:"assistant",content:"",partial:true))
                }
                chats.append(chat)
            } else { unreadable += 1 }
        }
        return (chats.sorted { $0.date > $1.date },unreadable)
    }
    func save(_ chat: Chat) throws {
        let data = try JSONEncoder().encode(chat)
        let url = file(chat.id)
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    func trash(_ chat: Chat) throws {
        try FileManager.default.trashItem(at:file(chat.id),resultingItemURL:nil)
    }
}

struct WorkerEvent: Decodable {
    let kind, text: String
}

final class Worker {
    private let task = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writes = DispatchQueue(label:"local.models.input")
    private let receive: (WorkerEvent) -> Void
    private let ended: (Int32) -> Void

    init(_ model: Model, options:Options, receive: @escaping (WorkerEvent) -> Void, ended: @escaping (Int32) -> Void) throws {
        self.receive = receive
        self.ended = ended
        task.executableURL = Locations.runtime
        task.arguments = ["-I","-B","-u",Locations.resources.appendingPathComponent("worker.py").path,model.id,try options.arguments()]
        task.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path, "USER":NSUserName(),
                            "TMPDIR":NSTemporaryDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        task.currentDirectoryURL = Locations.agents
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            let stream = output.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = stream.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of:10) {
                    if let msg = try? JSONDecoder().decode(WorkerEvent.self,from:buffer[..<nl]) {
                        DispatchQueue.main.async { receive(msg) }
                    }
                    buffer.removeSubrange(...nl)
                }
            }
            task.waitUntilExit()
            let status = task.terminationStatus
            DispatchQueue.main.async { ended(status) }
        }
    }

    func send(_ turns: [Turn]) throws {
        let messages = turns.map { ["role":$0.role,"content":$0.content] }
        var data = try JSONSerialization.data(withJSONObject:["messages":messages])
        data.append(10)
        let payload = data
        writes.async { [self] in
            do { try input.fileHandleForWriting.write(contentsOf:payload) }
            catch { DispatchQueue.main.async { self.receive(WorkerEvent(kind:"error", text:error.localizedDescription)) } }
        }
    }

    func stop() {
        writes.async { [self] in try? input.fileHandleForWriting.close() }
    }
}

enum Phase: String {
    case idle = "Unloaded", loading = "Loading", ready = "Ready", generating = "Responding", stopping = "Unloading"
}

@MainActor
final class Library: ObservableObject {
    let models: [Model]
    let files: ChatFiles
    @Published var options: Options
    @Published var model: Model
    @Published var chats: [Chat] = []
    @Published var chat: Chat
    @Published var draft = ""
    @Published var phase = Phase.idle
    @Published var issue: String?
    @Published var saveIssue: String?
    @Published var focus = 0
    @Published var tab = 0
    private var worker: Worker?
    private var pendingSend = false
    private var pendingProject: URL?
    private var drafts: [String:String] = [:]
    private var lastSave = Date.distantPast
    private var hitLimit = false

    var busy: Bool { phase == .generating || phase == .loading || phase == .stopping }
    var canSend: Bool { !busy && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var draftKey: String { chat.turns.isEmpty ? model.id : chat.id.uuidString }

    init(folder: URL = Locations.support.appendingPathComponent("Chats")) {
        let url = Locations.resources.appendingPathComponent("models.json")
        // The catalog ships inside the signed application.
        models = try! JSONDecoder().decode([Model].self,from:Data(contentsOf:url))
        let initial = UserDefaults.standard.string(forKey:"lastModel")
        let first = models.first { $0.id == initial } ?? models[0]
        options = Options.read(first)
        model = first
        chat = Chat(model:first.id)
        files = ChatFiles(directory:folder)
        do {
            let (history,skipped) = try files.load()
            chats = history
            if skipped > 0 { saveIssue = "Couldn’t open \(skipped) saved chats. Their files are unchanged." }
        } catch { saveIssue = "Can’t open the chat folder. \(error.localizedDescription)" }
    }

    func save() {
        guard !chat.turns.isEmpty else { return }
        chat.date = Date()
        chats.removeAll { $0.id == chat.id }
        chats.insert(chat,at:0)
        do { try files.save(chat); lastSave = Date() }
        catch { saveIssue = "Couldn’t save this chat. \(error.localizedDescription)" }
    }

    func remove(_ item: Chat) {
        guard !busy else { return }
        do {
            try files.trash(item)
            chats.removeAll { $0.id == item.id }
            drafts[item.id.uuidString] = nil
            if chat.id == item.id { draft = ""; newChat() }
        } catch { issue = "Couldn’t move the chat to Trash. \(error.localizedDescription)" }
    }

    func newChat() { select(model) }

    func select(_ next: Model, history: Chat? = nil) {
        guard !busy else { return }
        if model.id != next.id && worker != nil { unload() }
        drafts[draftKey] = draft
        options = Options.read(next)
        model = next
        chat = history ?? Chat(model:next.id)
        draft = drafts[draftKey] ?? ""
        issue = nil
        focus += 1
        UserDefaults.standard.set(next.id,forKey:"lastModel")
    }

    func open(_ item: Chat) {
        guard let next = models.first(where: { $0.id == item.model }) else {
            issue = "This model isn’t installed."
            return
        }
        select(next,history:item)
    }

    func load() {
        guard worker == nil else { return }
        phase = .loading
        issue = nil
        do {
            worker = try Worker(model,options:options,receive:{ [weak self] in self?.receive($0) },ended:{ [weak self] in self?.exit($0) })
        } catch {
            phase = .idle
            pendingSend = false
            pendingProject = nil
            issue = "Can’t start the runtime in Documents/Agents. \(error.localizedDescription)"
        }
    }

    func send() {
        guard canSend else { return }
        if phase == .idle { pendingSend = true; load(); return }
        guard phase == .ready, let worker else { return }
        let text = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        drafts[draftKey] = nil
        draft = ""
        issue = nil
        hitLimit = false
        let user = Turn(role:"user",content:text)
        // Don't send interrupted exchanges back to the model.
        var context: [Turn] = []
        if !options.system.isEmpty { context.append(Turn(role:"system",content:options.system)) }
        for i in stride(from:1,to:chat.turns.count,by:2) where !chat.turns[i].partial {
            context.append(contentsOf:chat.turns[(i-1)...i])
        }
        chat.turns += [user,Turn(role:"assistant",content:"",partial:true)]
        phase = .generating
        save()
        do { try worker.send(context + [user]) }
        catch { failed(error.localizedDescription) }
    }

    func retry() {
        guard !busy,chat.turns.count >= 2,chat.turns.last?.partial == true else { return }
        draft = chat.turns[chat.turns.count-2].content
        chat.turns.removeLast(2)
        send()
    }

    private func failed(_ message:String) {
        if phase == .generating { save() }
        pendingSend = false
        pendingProject = nil
        issue = message
        if phase == .generating { phase = .ready }
    }

    private func receive(_ e:WorkerEvent) {
        guard phase != .stopping else { return }
        switch e.kind {
        case "ready":
            phase = .ready
            if pendingSend { pendingSend = false; send() }
            else if let project = pendingProject { pendingProject = nil; launchPi(project) }
            else { focus += 1 }
        case "delta" where phase == .generating:
            chat.turns[chat.turns.count-1].content += e.text
            if Date().timeIntervalSince(lastSave)>2 { save() }
        case "limit": hitLimit = true
        case "done" where phase == .generating:
            chat.turns[chat.turns.count-1].partial = false
            if hitLimit { issue = "Reply reached the selected token limit. Ask the model to continue." }
            phase = .ready
            save()
            focus += 1
        case "error": failed(e.text)
        case "fatal": failed(e.text); phase = .stopping
        default: break
        }
    }

    private func exit(_ status:Int32) {
        if phase != .stopping {
            failed("The runtime ended unexpectedly (\(status)). Load the model to retry.")
        }
        worker = nil
        phase = .idle
    }

    func unload() {
        guard worker != nil, phase != .stopping else { return }
        if phase == .generating { save() }
        pendingSend = false
        pendingProject = nil
        phase = .stopping
        worker?.stop()
    }

    func chooseProject() {
        guard !busy,model.pi == true else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a folder where Pi can read files, edit code and run commands. Keep this model loaded while using Pi."
        panel.prompt = "Open Pi"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,let folder = panel.url else { return }
        if phase == .idle { pendingProject = folder; load() }
        else { launchPi(folder) }
    }

    private func launchPi(_ folder: URL) {
        func quote(_ str:String) -> String { "'" + str.replacingOccurrences(of:"'",with:"'\\''") + "'" }
        let tool = Locations.resources.appendingPathComponent("pi")
        var environment = "export FLINT_RUNTIME=" + quote(options.profile) + "\n"
        if model.id == "flint" && options.version != "original" {
            environment += "export LOCAL_REC_VERSION=" + quote(options.version) + "\n"
        }
        let script = "#!/bin/bash\nset -eu\ncd -- " + quote(folder.path) + "\n" + environment + "exec " + quote(tool.path) + " " + quote(model.id) + "\n"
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
