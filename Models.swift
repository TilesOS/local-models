import Foundation

enum Locations {
    static let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Agents")
    static let library = agents.appendingPathComponent("MLX")
    static let runtime = agents.appendingPathComponent("Local Models/runtime/app-omlx-mac26-arm64@36/bin/python")
    static let resources = Bundle.main.resourceURL!
    // Test builds set LMSupport so they never touch real chats.
    static let support = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent(Bundle.main.object(forInfoDictionaryKey:"LMSupport") as? String ?? "Local Models")
    static let added = support.appendingPathComponent("models.json")
    /// Unfinished downloads wait here, away from the model folders.
    static let downloads = support.appendingPathComponent("Downloads")
    /// Finished ones move here. Test builds keep theirs with the rest of their data.
    static let models = Bundle.main.object(forInfoDictionaryKey:"LMSupport") == nil ? agents : support
    static var environment: [String:String] {
        ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"USER":NSUserName(),"TMPDIR":NSTemporaryDirectory(),
         "PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LOCAL_MODELS_SUPPORT":support.path]
    }
}

enum Family: String, Codable, CaseIterable, Identifiable {
    case rec, ollama, llama, mlx
    var id: String { rawValue }
}

struct Model: Codable, Identifiable, Equatable {
    struct Defaults: Codable, Equatable { var temp, topP, topK: Double?; var context: Int? }
    let id, name, variant, engine, path, size, detail: String
    let family: Family
    var pi, web, added: Bool?
    var port, contextMax: Int?
    var thinking, helper, launcher, label: String?
    var efforts: [String]?
    var defaults: Defaults?

    var title: String { label ?? name }
    var folder: URL {
        guard path.hasPrefix("/") else { return Locations.agents.appendingPathComponent(path) }
        let url = URL(fileURLWithPath:path)
        return url.pathExtension == "gguf" ? url.deletingLastPathComponent() : url
    }
    var longest: Int { contextMax ?? 32768 }
    var canToggleThinking: Bool { thinking == "toggle" }
    var installed: Bool { !path.isEmpty }

    /// Stands in for a model that was taken off the list, so its chats stay readable.
    static func missing(_ id: String) -> Model {
        Model(id:id,name:"Removed model",variant:"",engine:"",path:"",size:"",detail:"",family:.mlx)
    }
}

/// Built-in models ship in the app. Added ones are plain JSON in Application Support, kept byte-for-byte as the inspector wrote them.
enum Catalog {
    static func load(builtin: Data, added: [[String:Any]]) -> [Model] {
        var models = (try? JSONDecoder().decode([Model].self,from:builtin)) ?? []
        for entry in added {
            guard let data = try? JSONSerialization.data(withJSONObject:entry),
                  let model = try? JSONDecoder().decode(Model.self,from:data),
                  !models.contains(where:{ $0.id == model.id }) else { continue }
            models.append(model)
        }
        let names = Dictionary(grouping:models,by:\.name)
        for i in models.indices where (names[models[i].name]?.count ?? 0) > 1 {
            let tail = models[i].variant.components(separatedBy:" · ").last ?? ""
            models[i].label = models[i].name + " · " + tail
        }
        return models
    }
    static func readAdded(_ url: URL = Locations.added) -> [[String:Any]] {
        guard let data = try? Data(contentsOf:url) else { return [] }
        return (try? JSONSerialization.jsonObject(with:data) as? [[String:Any]]) ?? []
    }
    static func writeAdded(_ entries: [[String:Any]],to url: URL = Locations.added) throws {
        let data = try JSONSerialization.data(withJSONObject:entries,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:url,options:.atomic)
    }
}

struct Options: Codable, Equatable {
    var version = "original"
    var context = 32768
    var limit = 4096
    var profile = "prefill"
    var flash = "auto"
    var cache = "f16"
    var threads = 0
    var batch = 512
    var kv = 0
    var helper = true
    var thinking = false
    var effort = "low"
    var custom = false
    var temp = 0.65
    var topP = 0.95
    var topK = 40
    var seed = -1
    var system = ""

    init(_ model: Model) {
        context = model.defaults?.context ?? min(32768,model.longest)
        limit = min(4096,context/2)
        if let t = model.defaults?.temp { temp = min(max(t,0),2) }
        if let p = model.defaults?.topP { topP = min(max(p,0.01),1) }
        if let k = model.defaults?.topK { topK = min(max(Int(k),1),200) }
    }

    /// Settings saved by an older or newer version. Each field is taken on its own, so one unknown or
    /// missing field never discards the rest.
    static func restore(_ data: Data?,for model: Model) -> Options {
        var result = Options(model)
        guard let data, let saved = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let base = try? JSONEncoder().encode(result),
              var fields = (try? JSONSerialization.jsonObject(with:base)) as? [String:Any] else { return result }
        for (key,value) in saved where fields[key] != nil {
            var trial = fields
            trial[key] = value
            if let data = try? JSONSerialization.data(withJSONObject:trial), let good = try? JSONDecoder().decode(Options.self,from:data) {
                fields = trial
                result = good
            }
        }
        result.context = min(max(result.context,4096),model.longest)
        result.limit = min(max(result.limit,64),result.context/2)
        return result
    }
    static func read(_ model: Model) -> Options { restore(UserDefaults.standard.data(forKey:"options."+model.id),for:model) }
    func write(for model: Model) { UserDefaults.standard.set(try? JSONEncoder().encode(self),forKey:"options."+model.id) }

    /// System prompts belong in the message pipe, never the process list.
    func arguments() throws -> Data {
        var settings = self
        settings.system = ""
        return try JSONEncoder().encode(settings)
    }
    /// The settings that are fixed while a model is in memory. Matches LOADED in worker.py.
    func loadKey(_ family: Family) -> [String] {
        switch family {
        case .rec: return [version,"\(context)",profile]
        case .ollama: return [version,"\(context)"]
        case .llama: return [version,"\(context)",flash,cache,"\(threads)","\(helper)"]
        case .mlx: return [version,"\(helper)"]
        }
    }
    var displayVersion: String { version.replacingOccurrences(of:"_",with:" / ") }
}

struct Stats: Codable, Equatable {
    var prompt, output, context: Int?
    var tps, first, seconds: Double?
    var reason: String?
    var used: Int? { prompt.map { $0 + (output ?? 0) } }
}

struct Turn: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String
    var content: String
    var partial = false
    /// Why a partial reply ended: "stopped" by the user or "failed".
    var outcome: String?
    var note: String?
    var thoughts: String?
    var thoughtSeconds: Double?
    var stats: Stats?
    var user: Bool { role == "user" }
}
extension Turn {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        self.init(id:(try? c.decode(UUID.self,forKey:.id)) ?? UUID(),
                  role:try c.decode(String.self,forKey:.role),
                  content:(try? c.decode(String.self,forKey:.content)) ?? "",
                  partial:(try? c.decode(Bool.self,forKey:.partial)) ?? false,
                  outcome:try? c.decode(String.self,forKey:.outcome),
                  note:try? c.decode(String.self,forKey:.note),
                  thoughts:try? c.decode(String.self,forKey:.thoughts),
                  thoughtSeconds:try? c.decode(Double.self,forKey:.thoughtSeconds),
                  stats:try? c.decode(Stats.self,forKey:.stats))
    }
}

struct Chat: Identifiable, Codable, Equatable {
    var id = UUID()
    var model: String
    var date = Date()
    var turns: [Turn] = []
    var name: String?
    var title: String {
        if let name, !name.isEmpty { return name }
        return String((turns.first?.content ?? "New chat").split(whereSeparator:\.isWhitespace).joined(separator:" ").prefix(80))
    }

    /// What the model sees when answering the last question. A stopped reply stays in the conversation as far as it got.
    /// If it was stopped before any text appeared, a short note takes its place. Joining the two questions instead
    /// makes the model answer the stopped one again.
    func messages(system: String) -> [[String:String]] {
        var result: [[String:String]] = system.isEmpty ? [] : [["role":"system","content":system]]
        for i in stride(from:0,to:turns.count,by:2) {
            let question = turns[i].content
            let reply = i+1 < turns.count ? turns[i+1] : nil
            if i+2 >= turns.count {
                result.append(["role":"user","content":question])
            } else if let reply, !reply.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                result += [["role":"user","content":question],["role":"assistant","content":reply.content]]
            } else if reply?.outcome == "stopped" {
                result += [["role":"user","content":question],["role":"assistant","content":"(The user stopped this reply before it began.)"]]
            }
        }
        return result
    }
}
extension Chat {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        self.init(id:try c.decode(UUID.self,forKey:.id),
                  model:try c.decode(String.self,forKey:.model),
                  date:(try? c.decode(Date.self,forKey:.date)) ?? .distantPast,
                  turns:try c.decode([Turn].self,forKey:.turns),
                  name:try? c.decode(String.self,forKey:.name))
    }
}

struct ChatFiles {
    let directory: URL

    func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    func load() throws -> ([Chat],Int) {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var chats: [Chat] = []
        var unreadable = 0
        for url in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) where url.pathExtension == "json" {
            if var chat = try? JSONDecoder().decode(Chat.self,from:Data(contentsOf:url)),
               chat.id.uuidString == url.deletingPathExtension().lastPathComponent {
                if chat.turns.last?.user == true { chat.turns.append(Turn(role:"assistant",content:"",partial:true)) }
                chats.append(chat)
            } else { unreadable += 1 }
        }
        return (chats.sorted { $0.date > $1.date },unreadable)
    }
    func save(_ chat: Chat) throws {
        let url = file(chat.id)
        try JSONEncoder().encode(chat).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    func trash(_ chat: Chat) throws { try FileManager.default.trashItem(at:file(chat.id),resultingItemURL:nil) }
}

/// The line above the message box in a new chat.
enum Greeting {
    static let all = ["What’s on your mind?","What are you working on?","Where should we start?","What can I help with?","What would you like to know?",
                      "Ready when you are.","What’s next?","What are we making today?","Ask me anything.","Got a question?","Let’s figure it out."]
    /// Any phrase but the last one.
    static func next(after last: String = "") -> String { all.filter { $0 != last }.randomElement() ?? all[0] }
}

/// Sidebar groups, newest first.
func grouped(_ chats: [Chat],now: Date = Date(),calendar: Calendar = .current) -> [(title:String,chats:[Chat])] {
    var groups: [(title:String,chats:[Chat])] = []
    let today = calendar.startOfDay(for:now)
    for chat in chats {
        let days = calendar.dateComponents([.day],from:calendar.startOfDay(for:chat.date),to:today).day ?? 0
        let title: String
        switch days {
        case ...0: title = "Today"
        case 1: title = "Yesterday"
        case 2...7: title = "Previous 7 days"
        case 8...30: title = "Previous 30 days"
        default: title = chat.date.formatted(.dateTime.month(.wide).year())
        }
        if groups.last?.title == title { groups[groups.count-1].chats.append(chat) }
        else { groups.append((title,[chat])) }
    }
    return groups
}
