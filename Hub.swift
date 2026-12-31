import Foundation
import Metal

// Hugging Face search, and the choices made from it. Nothing here runs until Discover is opened.

struct HubError: LocalizedError, Equatable {
    var text: String
    /// Worth trying again without being asked, such as a dropped connection.
    var passing = false
    var errorDescription: String? { text }
    init(_ text: String,passing: Bool = false) { self.text = text; self.passing = passing }
}

struct HubFile: Codable, Equatable {
    var path: String
    var size: Int64
    /// SHA-256 for large files. Small ones carry a Git blob hash instead.
    var sha256, blob: String?
}

struct Repo: Equatable {
    let id: String
    let sha, pipeline, kind, arch: String?
    let downloads: Int
    let updated: Date?
    let gated, mlx, gguf, template: Bool
    let architectures: [String]
    let bits: Int?
    let size: Int64?

    var author: String { String(id.prefix { $0 != "/" }) }
    var name: String { String(id.drop { $0 != "/" }.dropFirst()) }
    var page: URL { URL(string:"https://huggingface.co/" + id) ?? URL(string:"https://huggingface.co")! }

    init?(_ json: [String:Any]) {
        guard let id = json["id"] as? String, id.range(of:#"^[\w.-]+/[\w.-]+$"#,options:.regularExpression) != nil,
              !id.contains(".."), json["private"] as? Bool != true, json["disabled"] as? Bool != true else { return nil }
        let config = json["config"] as? [String:Any] ?? [:], header = json["gguf"] as? [String:Any] ?? [:]
        let tags = json["tags"] as? [String] ?? []
        self.id = id
        sha = json["sha"] as? String
        pipeline = json["pipeline_tag"] as? String
        kind = config["model_type"] as? String
        arch = header["architecture"] as? String
        downloads = json["downloads"] as? Int ?? 0
        updated = (json["lastModified"] as? String).flatMap { try? Date($0,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:true)) }
        gated = json["gated"].map { !($0 is NSNull) && ($0 as? Bool) != false } ?? false
        size = ((json["safetensors"] as? [String:Any])?["totalFileSize"] as? NSNumber)?.int64Value
        mlx = (tags.contains("mlx") || json["library_name"] as? String == "mlx") && kind != nil
        gguf = tags.contains("gguf") || !header.isEmpty
        architectures = config["architectures"] as? [String] ?? []
        template = header["chat_template"] != nil || config["chat_template_jinja"] != nil
            || (config["tokenizer_config"] as? [String:Any])?["chat_template"] != nil
        bits = Quant.bits(id) ?? (config["quantization_config"] as? [String:Any])?["bits"] as? Int
    }

    /// Chat models only. Draft helpers, embedders and image models share the same tags.
    var chats: Bool {
        let helper = #"(?i)(dflash|draft|lilicorr|assistant|speculator|eagle|embed|rerank|lora\b|-dev$)"#
        return (mlx || gguf) && template && name.range(of:helper,options:.regularExpression) == nil
            && [nil,"text-generation","image-text-to-text","any-to-any"].contains(pipeline)
    }
}

enum Quant {
    private static let pattern = #"(?i)(?:^|[-_.])((?:ud-)?(?:p?[it]?q\d(?:_[a-z0-9]+)*|bf16|fp?16|fp?32|mxfp4|nvfp4|\d{1,2}-?bit))(?=$|[-_.])"#
    static func label(_ name: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern:pattern),
              let match = regex.matches(in:name,range:NSRange(name.startIndex...,in:name)).last,
              let range = Range(match.range(at:1),in:name) else { return nil }
        return String(name[range])
    }
    static func bits(_ name: String) -> Int? {
        guard let label = label(name)?.lowercased() else { return nil }
        if label.contains("fp4") { return 4 }
        return Int(label.drop { !$0.isNumber }.prefix { $0.isNumber })
    }
    /// The number format a GGUF label stands for: UD-Q4_K_XL is q4, PTQ1_0 is ptq1.
    static func format(_ label: String) -> String? {
        label.lowercased().range(of:#"p?[it]?q\d"#,options:.regularExpression).map { String(label.lowercased()[$0]) }
    }
    /// Billions of parameters, when the name says so.
    static func billions(_ name: String) -> Double? {
        guard let range = name.range(of:#"(?i)(?<=^|[-_])\d+(\.\d+)?b(?=$|[-_.])"#,options:.regularExpression) else { return nil }
        return Double(name[range].dropLast())
    }
    /// Qwen3.8-27B-MLX-6bit and Qwen3.8-27B-GGUF are the same model.
    static func base(_ name: String) -> String {
        var text = name
        while let label = label(text), let range = text.range(of:label,options:.backwards) { text.removeSubrange(range) }
        let parts = text.split { "-_".contains($0) }.filter { !["mlx","gguf"].contains($0.lowercased()) }
        return parts.isEmpty ? name : parts.joined(separator:"-")
    }
    static func title(_ base: String) -> String {
        let words = base.split(separator:"-").map { word -> String in
            if word.range(of:#"^(?i)(a?\d+(\.\d+)?b|it|vl)$"#,options:.regularExpression) != nil { return word.uppercased() }
            return String(word)
        }
        let text = words.joined(separator:" ")
        if text.hasPrefix("gpt oss") { return "gpt-oss" + text.dropFirst(7) }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// How comfortably a model sits in this Mac's memory: its weights plus about 2 GB for the conversation.
enum Fit: Int, Comparable {
    case well, tight, large
    static func < (a: Fit,b: Fit) -> Bool { a.rawValue < b.rawValue }
    var title: String { ["Runs well","Tight","Too large"][rawValue] }
}

struct Machine {
    var memory: Int64
    /// The most macOS lets the graphics processor hold.
    var budget: Int64
    static let this: Machine = {
        let memory = Int64(ProcessInfo.processInfo.physicalMemory)
        return Machine(memory:memory,budget:MTLCreateSystemDefaultDevice().map { Int64($0.recommendedMaxWorkingSetSize) } ?? memory*3/4)
    }()
    func need(_ size: Int64) -> Int64 { size + 2 << 30 }
    func fit(_ size: Int64) -> Fit {
        let need = need(size)
        return need > budget ? .large : Double(need) <= Double(memory)*0.65 ? .well : .tight
    }
    /// Leaves room for other apps, and replies faster than the largest version that fits.
    func comfortable(_ size: Int64) -> Bool { Double(need(size)) <= Double(memory)*0.45 }
}

/// Model types the installed runtimes can open. Empty means unknown, and nothing is ruled out.
struct Support: Equatable {
    var mlx: Set<String> = []
    var llama: Set<String> = []
    var formats: Set<String> = []
}

struct Version: Identifiable, Equatable {
    enum Engine: String, Codable { case mlx = "MLX", gguf = "GGUF" }
    let repo: Repo
    let engine: Engine
    let label: String
    let bits: Int
    let size: Int64
    /// GGUF versions list their own files. MLX versions are the whole repository.
    var files: [HubFile] = []
    var id: String { repo.id + (files.first.map { "/" + $0.path } ?? "") }
    var title: String { engine.rawValue + " " + label }

    func problem(_ support: Support) -> String? {
        if repo.gated { return "Needs a Hugging Face account" }
        if engine == .mlx {
            if repo.architectures.contains(where:{ $0.lowercased().contains("draft") }) { return "Helper for another model" }
            if let kind = repo.kind, !support.mlx.isEmpty, !support.mlx.contains(kind) { return "Not supported yet" }
        } else {
            // The listing can describe a helper file in the same repository, so that one proves nothing.
            if let arch = repo.arch, arch != "dflash", !support.llama.isEmpty, !support.llama.contains(arch) { return "Not supported yet" }
            if let format = Quant.format(label), !support.formats.isEmpty, !support.formats.contains(format) { return "Not supported yet" }
        }
        return nil
    }

    static func mlx(_ repo: Repo) -> Version? {
        guard repo.mlx, let size = repo.size, size > 0 else { return nil }
        let bits = repo.bits ?? 16
        return Version(repo:repo,engine:.mlx,label:"\(bits)-bit",bits:bits,size:size)
    }

    /// One version per quantization. Files split into parts count as one.
    static func gguf(_ repo: Repo,_ files: [HubFile]) -> [Version] {
        let other = #"(?i)(mmproj|imatrix|lora\b|dflash|dspark|draft|assistant|encoder|eagle\d?-|\bvae\b|(^|/)mtp-)"#
        let part = #"-\d{5}-of-(\d{5})(?=\.gguf$)"#
        let models = files.filter { $0.path.lowercased().hasSuffix(".gguf") && $0.path.range(of:other,options:.regularExpression) == nil }
        let versions = Dictionary(grouping:models) { $0.path.replacingOccurrences(of:part,with:"",options:.regularExpression) }.compactMap { (path: String,parts: [HubFile]) -> Version? in
            let parts = parts.sorted { $0.path < $1.path }
            if let range = parts[0].path.range(of:part,options:.regularExpression),
               let count = Int(parts[0].path[range].suffix(5)), count != parts.count { return nil }
            let name = String((path as NSString).lastPathComponent.dropLast(5))
            let known = Quant.label(name), size = parts.reduce(0) { $0 + $1.size }
            let bits = known.flatMap(Quant.bits) ?? repo.bits ?? 16
            // A 27B model can't be 1 GB at 4 bits. That is a helper that kept the model's name.
            if known != nil, let billions = Quant.billions(repo.name), Double(size) < billions * 1e9 * Double(bits) / 8 * 0.5 { return nil }
            var label = known ?? "Standard"
            if let known, let range = name.range(of:known,options:String.CompareOptions.backwards), range.upperBound < name.endIndex {
                label += " " + name[range.upperBound...].trimmingCharacters(in:CharacterSet(charactersIn:"-_."))
            }
            return Version(repo:repo,engine:.gguf,label:label,bits:bits,size:size,files:parts)
        }
        let repeats = Dictionary(grouping:versions,by:\.label).filter { $0.value.count > 1 }
        return versions.map { item in
            guard repeats[item.label] != nil, let file = item.files.first else { return item }
            return Version(repo:repo,engine:.gguf,label:(file.path as NSString).lastPathComponent,bits:item.bits,size:item.size,files:item.files)
        }.sorted { ($0.size,$0.label) < ($1.size,$1.label) }
    }

    /// The one to offer first: the best quality that leaves the Mac comfortable, or the smallest sound one that fits.
    static func suggested(_ all: [Version],_ support: Support,_ machine: Machine) -> Version? {
        var usable = all.filter { $0.problem(support) == nil && machine.fit($0.size) != .large }
        // Full precision costs far more memory for no difference you'd notice.
        if usable.contains(where:{ $0.bits <= 8 }) { usable.removeAll { $0.bits > 8 } }
        func rank(_ v: Version) -> Int {
            if v.engine == .mlx { return 0 }
            let l = v.label.uppercased()
            return l.hasSuffix("K_M") ? 1 : l.hasSuffix("K_XL") ? 2 : l.hasSuffix("K_S") ? 3 : 4
        }
        func best(_ list: [Version],_ order: (Version,Version) -> Bool) -> Version? { list.min(by:order) }
        let easy = usable.filter { (4...8).contains($0.bits) && machine.comfortable($0.size) }
        if let pick = best(easy,{ (-$0.bits,rank($0),$0.size) < (-$1.bits,rank($1),$1.size) }) { return pick }
        for fit in [Fit.well,.tight] {
            let list = usable.filter { machine.fit($0.size) == fit }
            if let pick = best(list.filter { $0.bits >= 4 },{ ($0.bits,rank($0),$0.size) < ($1.bits,rank($1),$1.size) }) { return pick }
            if let pick = best(list,{ (-$0.bits,rank($0),$0.size) < (-$1.bits,rank($1),$1.size) }) { return pick }
        }
        return nil
    }
}

/// One model from one publisher, gathered from all of its repositories.
struct Listing: Identifiable, Equatable {
    let author, base: String
    var repos: [Repo]
    var id: String { author + "/" + base.lowercased() }
    var title: String { Quant.title(base) }
    var downloads: Int { repos.reduce(0) { $0 + $1.downloads } }
    var updated: Date? { repos.compactMap(\.updated).max() }
    var ready: [Version] { repos.compactMap(Version.mlx) }
    /// Repositories whose versions are only known from their file list.
    var unread: [Repo] { repos.filter { $0.gguf || ($0.mlx && $0.size == nil) } }

    static func group(_ repos: [Repo]) -> [Listing] {
        var order: [String] = [], found: [String:Listing] = [:], seen = Set<String>()
        for repo in repos where repo.chats && seen.insert(repo.id).inserted {
            let item = Listing(author:repo.author,base:Quant.base(repo.name),repos:[repo])
            if found[item.id] == nil { order.append(item.id); found[item.id] = item }
            else { found[item.id]!.repos.append(repo) }
        }
        return order.compactMap { found[$0] }.sorted { ($0.downloads,$1.id) > ($1.downloads,$0.id) }
    }
}

enum Publishers {
    static let first = "lmstudio-community"
    static let trusted = [first,"prism-ml","unsloth"]
    static func rank(_ author: String) -> Int { trusted.firstIndex(of:author) ?? trusted.count }
}

struct Hub {
    var support = Support()
    var host = URL(string:"https://huggingface.co")!
    var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent":"LocalModels"]
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration:config)
    }()

    private static let fields = ["downloads","gated","lastModified","config","gguf","safetensors","pipeline_tag","tags","library_name","sha","private","disabled"]

    static func check(_ response: URLResponse?) throws {
        guard let code = (response as? HTTPURLResponse)?.statusCode, code >= 400 else { return }
        switch code {
        case 401,403: throw HubError("This model needs a Hugging Face account. Accept its terms on its page first.")
        case 404: throw HubError("This model is no longer on Hugging Face.")
        case 429: throw HubError("Hugging Face is limiting requests. Try again in a few minutes.",passing:true)
        case 500...: throw HubError("Hugging Face isn’t responding right now. Try again soon.",passing:true)
        default: throw HubError("Hugging Face refused the request (\(code)).")
        }
    }
    static func explain(_ error: Error) -> HubError {
        if let error = error as? HubError { return error }
        guard let error = error as? URLError else { return HubError(error.localizedDescription) }
        switch error.code {
        case .notConnectedToInternet,.dataNotAllowed: return HubError("This Mac is offline.",passing:true)
        case .secureConnectionFailed,.serverCertificateUntrusted,.serverCertificateHasBadDate,.serverCertificateHasUnknownRoot,.serverCertificateNotYetValid:
            return HubError("Couldn’t make a secure connection to Hugging Face.")
        default: return HubError("The connection to Hugging Face dropped.",passing:true)
        }
    }

    private func get(_ path: String,_ query: [(String,String)]) async throws -> Any {
        var parts = URLComponents(url:host.appendingPathComponent("api/" + path),resolvingAgainstBaseURL:false)!
        parts.queryItems = query.map { URLQueryItem(name:$0.0,value:$0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        let (data,response) = try await session.data(from:parts.url!)
        try Self.check(response)
        return try JSONSerialization.jsonObject(with:data)
    }

    func models(author: String? = nil,search: String = "",format: String? = nil,limit: Int) async throws -> [Repo] {
        var query = [("sort","downloads"),("limit",String(limit))] + Self.fields.map { ("expand",$0) }
        if let author { query.append(("author",author)) }
        if !search.isEmpty { query.append(("search",search)) }
        if let format { query.append(("filter",format)) }
        return (try await get("models",query) as? [[String:Any]] ?? []).compactMap(Repo.init)
    }

    /// Trusted publishers first, then everyone else by downloads.
    func search(_ text: String) async throws -> [Listing] {
        let words = Self.terms(text)
        async let first = models(author:words.author ?? Publishers.first,search:words.text,limit:60)
        var repos: [Repo] = []
        if words.author == nil {
            async let second = models(author:Publishers.trusted[1],search:words.text,limit:30)
            async let third = models(author:Publishers.trusted[2],search:words.text,limit:30)
            async let mlx = models(search:words.text,format:"mlx",limit:50)
            async let gguf = models(search:words.text,format:"gguf",limit:50)
            repos = try await second + third + mlx + gguf
        }
        repos = try await first + repos
        let groups = Listing.group(repos)
        return groups.enumerated().sorted { (Publishers.rank($0.element.author),$0.offset) < (Publishers.rank($1.element.author),$1.offset) }.map(\.element)
    }
    /// Accepts words, publisher/model, or a pasted model address.
    static func terms(_ text: String) -> (author: String?,text: String) {
        var text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if let range = text.range(of:"huggingface.co/") { text = String(text[range.upperBound...]) }
        let parts = text.split(separator:"/").map(String.init)
        guard parts.count >= 2, !text.contains(" ") else { return (nil,text) }
        return (parts[0],String(parts[1].prefix { !"?#".contains($0) }))
    }

    /// Every file at one exact revision, so a download never mixes two versions of a model.
    func files(_ repo: Repo) async throws -> [HubFile] {
        let tree = try await get("models/\(repo.id)/tree/\(repo.sha ?? "main")",[("recursive","true")]) as? [[String:Any]] ?? []
        return tree.compactMap { item in
            guard item["type"] as? String == "file", let path = item["path"] as? String, Self.safe(path),
                  let size = (item["size"] as? NSNumber)?.int64Value else { return nil }
            let large = item["lfs"] as? [String:Any]
            return HubFile(path:path,size:size,sha256:large?["oid"] as? String,blob:large == nil ? item["oid"] as? String : nil)
        }
    }
    static func safe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && !path.split(separator:"/",omittingEmptySubsequences:false).contains { $0.isEmpty || $0.hasPrefix(".") }
    }
    /// The files an MLX model needs. Code is never downloaded.
    static func weights(_ files: [HubFile]) -> [HubFile] {
        files.filter { file in
            guard !file.path.contains("/") else { return false }
            let kind = (file.path as NSString).pathExtension.lowercased()
            return ["json","safetensors","jinja","model","tiktoken"].contains(kind) || file.path == "merges.txt" || file.path == "vocab.txt"
                || file.path.uppercased().hasPrefix("LICENSE")
        }
    }

    func address(_ repo: String,_ revision: String,_ path: String) -> URL {
        host.appendingPathComponent(repo).appendingPathComponent("resolve").appendingPathComponent(revision).appendingPathComponent(path)
    }

    /// Reads the architecture from the first bytes of a GGUF file, before committing to the rest.
    func architecture(_ url: URL) async throws -> String? {
        var request = URLRequest(url:url)
        request.setValue("bytes=0-65535",forHTTPHeaderField:"Range")
        let (bytes,response) = try await session.bytes(for:request)
        try Self.check(response)
        var data = Data()
        for try await byte in bytes { data.append(byte); if data.count == 65536 { break } }
        return Self.architecture(data)
    }
    static func architecture(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        var at = 24
        func number(_ count: Int) -> Int? {
            guard at + count <= bytes.count else { return nil }
            defer { at += count }
            let value = (0..<count).reduce(UInt64(0)) { $0 | UInt64(bytes[at+$1]) << UInt64(8*$1) }
            return Int(exactly:value)
        }
        func text() -> String? {
            guard let count = number(8), count <= bytes.count - at else { return nil }
            defer { at += count }
            return String(decoding:bytes[at..<at+count],as:UTF8.self)
        }
        guard bytes.count > 24, bytes.starts(with:Array("GGUF".utf8)) else { return nil }
        let widths = [0:1,1:1,2:2,3:2,4:4,5:4,6:4,7:1,10:8,11:8,12:8]
        while let key = text(), let kind = number(4) {
            if kind == 8 {
                guard let value = text() else { return nil }
                if key == "general.architecture" { return value }
            } else if let width = widths[kind] { at += width } else { return nil }
        }
        return nil
    }
}
