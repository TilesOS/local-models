import CryptoKit
import Foundation

/// Everything needed to finish a download later, saved beside its partial files.
struct Ticket: Codable, Equatable {
    var repo, revision, title, detail: String
    var engine: Version.Engine
    var files: [HubFile]
    /// Which version this is, so Discover can match it up again.
    var version: String
    var total: Int64 { files.reduce(0) { $0 + $1.size } }

    /// MLX/publisher/model or GGUF/publisher/model, the layout the library already uses.
    func folder(in root: URL) -> URL { root.appendingPathComponent(engine.rawValue).appendingPathComponent(repo) }
    func opens(in root: URL) -> URL {
        let folder = folder(in:root)
        return engine == .mlx ? folder : folder.appendingPathComponent(files[0].path)
    }
    func complete(in root: URL) -> Bool {
        let folder = folder(in:root)
        return !files.isEmpty && files.allSatisfy { Disk.size(folder.appendingPathComponent($0.path)) == $0.size }
    }
}

enum Disk {
    static func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath:url.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value }
    }
    static func free(_ url: URL) -> Int64? {
        var url = url
        while !FileManager.default.fileExists(atPath:url.path), url.path != "/" { url.deleteLastPathComponent() }
        return (try? url.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
    static func text(_ bytes: Int64) -> String {
        bytes < 999_500_000 ? "\(max(bytes,0)/1_000_000) MB" : String(format:"%.1f GB",Double(bytes)/1e9)
    }

    static func matches(_ url: URL,_ file: HubFile) throws -> Bool {
        guard size(url) == file.size else { return false }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        func digest<H: HashFunction>(_ hash: H) throws -> String {
            var hash = hash
            while true {
                try Task.checkCancellation()
                let more = try autoreleasepool { () -> Bool in
                    guard let data = try handle.read(upToCount:8 << 20), !data.isEmpty else { return false }
                    hash.update(data:data)
                    return true
                }
                if !more { break }
            }
            return hash.finalize().map { String(format:"%02x",$0) }.joined()
        }
        if let wanted = file.sha256 { return try digest(SHA256()) == wanted.lowercased() }
        if let wanted = file.blob {
            var hash = Insecure.SHA1()
            hash.update(data:Data("blob \(file.size)\0".utf8))
            return try digest(hash) == wanted.lowercased()
        }
        return true
    }
}

/// Fetches one file, carrying on from whatever is already there.
final class Fetch: NSObject, URLSessionDataDelegate {
    private let part: URL
    private let size, start: Int64
    private let progress: (Int64) -> Void
    private var handle: FileHandle?
    private var received: Int64
    private var problem: Error?
    private var done: CheckedContinuation<Void,Error>?

    private init(_ part: URL,size: Int64,progress: @escaping (Int64) -> Void) {
        self.part = part
        self.size = size
        self.progress = progress
        start = Disk.size(part) ?? 0
        received = start
    }

    static func run(_ url: URL,to part: URL,size: Int64,progress: @escaping (Int64) -> Void) async throws {
        let files = FileManager.default
        try files.createDirectory(at:part.deletingLastPathComponent(),withIntermediateDirectories:true)
        if let have = Disk.size(part), have > size { try files.removeItem(at:part) }
        if !files.fileExists(atPath:part.path) { files.createFile(atPath:part.path,contents:nil) }
        if Disk.size(part) == size { progress(size); return }

        let fetch = Fetch(part,size:size,progress:progress)
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent":"LocalModels","Accept-Encoding":"identity"]
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 7*24*3600
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration:config,delegate:fetch,delegateQueue:queue)
        var request = URLRequest(url:url)
        if fetch.start > 0 { request.setValue("bytes=\(fetch.start)-",forHTTPHeaderField:"Range") }
        let task = session.dataTask(with:request)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void,Error>) in
                queue.addOperation { fetch.done = c; task.resume() }
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession,dataTask: URLSessionDataTask,didReceive response: URLResponse,completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            try Hub.check(response)
            let http = response as? HTTPURLResponse
            let handle = try FileHandle(forWritingTo:part)
            self.handle = handle
            if start > 0, http?.statusCode == 206, http?.value(forHTTPHeaderField:"Content-Range")?.hasPrefix("bytes \(start)-") == true {
                try handle.seekToEnd()
            } else if http?.statusCode == 200 {
                // The server sent the whole file, so begin again.
                try handle.truncate(atOffset:0)
                received = 0
            } else { throw HubError("Hugging Face sent an unexpected answer.",passing:true) }
            completionHandler(.allow)
        } catch { problem = error; completionHandler(.cancel) }
    }
    func urlSession(_ session: URLSession,dataTask: URLSessionDataTask,didReceive data: Data) {
        guard problem == nil else { return }
        do {
            guard received + Int64(data.count) <= size else { throw HubError("The file is larger than Hugging Face said it would be.") }
            try handle?.write(contentsOf:data)
            received += Int64(data.count)
            progress(received)
        } catch { problem = error; dataTask.cancel() }
    }
    func urlSession(_ session: URLSession,task: URLSessionTask,didCompleteWithError error: Error?) {
        try? handle?.close()
        if let error = problem ?? error { done?.resume(throwing:error) }
        else if received < size { done?.resume(throwing:HubError("The connection to Hugging Face dropped.",passing:true)) }
        else { done?.resume() }
        done = nil
    }
}

/// Moves one ticket's files from Hugging Face into the model folders. Safe to stop and run again at any point.
struct Delivery {
    enum Step { case bytes(Int64), checking, trouble(String) }
    let ticket: Ticket
    let staging, root: URL
    var hub = Hub()
    var waits: [Double] = [2,5,10,20,30,60]

    func received() -> Int64 {
        let done = ticket.folder(in:root)
        return ticket.files.reduce(0) { sum,file in
            let whole = staging.appendingPathComponent(file.path)
            return sum + min(file.size,Disk.size(whole) ?? Disk.size(whole.appendingPathExtension("part")) ?? (Disk.size(done.appendingPathComponent(file.path)) == file.size ? file.size : 0))
        }
    }

    func run(_ report: @escaping (Step) -> Void) async throws -> URL {
        let files = FileManager.default
        let folder = ticket.folder(in:root)
        let left = ticket.total - received()
        if let free = Disk.free(root), free < left + 5_000_000_000 {
            throw HubError("Not enough disk space. This needs \(Disk.text(left)) with some to spare, and \(Disk.text(max(0,free))) is free.")
        }
        if ticket.engine == .gguf, let file = ticket.files.first, Disk.size(staging.appendingPathComponent(file.path + ".part")) == nil {
            try await checkArchitecture(file)
        }
        // Small files come first, so a model that can't run is caught before its weights.
        var before: Int64 = 0
        for file in ticket.files.sorted(by:{ ($0.size,$0.path) < ($1.size,$1.path) }) {
            try Task.checkCancellation()
            let whole = staging.appendingPathComponent(file.path), final = folder.appendingPathComponent(file.path)
            if Disk.size(whole) != file.size && Disk.size(final) != file.size {
                try await fetch(file,whole,before,report)
            }
            if file.path == "config.json" { try checkConfig(Disk.size(whole) == nil ? final : whole) }
            before += file.size
            report(.bytes(before))
        }
        try Task.checkCancellation()
        try files.createDirectory(at:folder.deletingLastPathComponent(),withIntermediateDirectories:true)
        for file in ticket.files {
            let whole = staging.appendingPathComponent(file.path), final = folder.appendingPathComponent(file.path)
            guard files.fileExists(atPath:whole.path) else { continue }
            if files.fileExists(atPath:final.path) {
                if try Disk.matches(final,file) { continue }
                throw HubError("“\(file.path)” already exists in \(ticket.repo) with different contents. Move that folder somewhere else, then try again.")
            }
            try files.createDirectory(at:final.deletingLastPathComponent(),withIntermediateDirectories:true)
            try files.moveItem(at:whole,to:final)
        }
        return ticket.opens(in:root)
    }

    private func fetch(_ file: HubFile,_ whole: URL,_ before: Int64,_ report: @escaping (Step) -> Void) async throws {
        let part = whole.appendingPathExtension("part")
        let url = hub.address(ticket.repo,ticket.revision,file.path)
        var tries = 0, damaged = false
        while true {
            let had = Disk.size(part) ?? 0
            do {
                try await Fetch.run(url,to:part,size:file.size) { report(.bytes(before + $0)) }
            } catch {
                try Task.checkCancellation()
                let problem = Hub.explain(error)
                if (Disk.size(part) ?? 0) > had { tries = 0 }
                guard problem.passing, tries < waits.count else { throw problem }
                report(.trouble(problem.text + " Trying again…"))
                try await Task.sleep(for:.seconds(waits[tries]))
                tries += 1
                continue
            }
            if file.size > 200_000_000 { report(.checking) }
            if try Disk.matches(part,file) {
                try FileManager.default.moveItem(at:part,to:whole)
                return
            }
            try FileManager.default.removeItem(at:part)
            if damaged { throw HubError("“\(file.path)” arrived damaged twice. Try again later.") }
            damaged = true
        }
    }

    private func checkArchitecture(_ file: HubFile) async throws {
        let found: String?
        do { found = try await hub.architecture(hub.address(ticket.repo,ticket.revision,file.path)) }
        catch { throw Hub.explain(error) }
        guard let found else { throw HubError("This file isn’t a readable GGUF model.") }
        if !hub.support.llama.isEmpty, !hub.support.llama.contains(found) || ["dflash","clip"].contains(found) {
            throw HubError("The installed llama.cpp can’t open “\(found)” models.")
        }
    }
    private func checkConfig(_ url: URL) throws {
        let config = (try? JSONSerialization.jsonObject(with:Data(contentsOf:url))) as? [String:Any] ?? [:]
        if config["model_file"] != nil || config["auto_map"] != nil {
            throw HubError("This model needs to run its own Python code, so it can’t be used here.")
        }
    }
}

/// One download as the window sees it.
@MainActor
final class Download: ObservableObject, Identifiable {
    enum State: Equatable { case waiting, running, checking, paused, failed(String), ready(String) }
    let ticket: Ticket
    let staging: URL
    nonisolated var id: String { ticket.version }
    @Published fileprivate(set) var state: State
    @Published fileprivate(set) var bytes: Int64
    @Published fileprivate(set) var trouble: String?
    @Published fileprivate(set) var rate: Double = 0
    fileprivate var task: Task<Void,Never>?
    fileprivate var run = 0
    private var mark: (time: Date,bytes: Int64)?

    fileprivate init(_ ticket: Ticket,_ staging: URL,_ state: State,_ bytes: Int64) {
        self.ticket = ticket
        self.staging = staging
        self.state = state
        self.bytes = bytes
    }
    var total: Int64 { ticket.total }
    var fraction: Double { total > 0 ? min(1,Double(bytes)/Double(total)) : 0 }
    var active: Bool { state == .running || state == .checking }
    var unfinished: Bool { if case .ready = state { false } else { true } }

    fileprivate func note(_ step: Delivery.Step) {
        switch step {
        case .checking: state = .checking
        case .trouble(let text): trouble = text; rate = 0; mark = nil
        case .bytes(let count):
            if state != .running { state = .running }
            if trouble != nil { trouble = nil }
            bytes = count
            let now = Date()
            guard let last = mark, count >= last.bytes else { mark = (now,count); return }
            let gap = now.timeIntervalSince(last.time)
            guard gap >= 1 else { return }
            let speed = Double(count - last.bytes)/gap
            rate = rate == 0 ? speed : rate*0.7 + speed*0.3
            mark = (now,count)
        }
    }
    fileprivate func still(_ next: State) { state = next; rate = 0; mark = nil; trouble = nil }

    var summary: String {
        switch state {
        case .waiting: return "Waiting"
        case .checking: return "Checking the files…"
        case .paused: return "Paused at \(Disk.text(bytes)) of \(Disk.text(total))"
        case .failed(let text): return text
        case .ready: return "Ready"
        case .running:
            if let trouble { return trouble }
            let amount = "\(Disk.text(bytes)) of \(Disk.text(total))"
            return rate > 1 ? amount + " · " + Self.left(Double(total - bytes)/rate) : amount
        }
    }
    static func left(_ seconds: Double) -> String {
        switch seconds {
        case ..<60: return "under a minute left"
        case ..<3600: return "\(Int((seconds/60).rounded(.up))) min left"
        default: return String(format:"%.1f hours left",seconds/3600)
        }
    }
}

/// The download list. One runs at a time and the rest wait. Unfinished ones come back paused after a restart.
@MainActor
final class Downloads: ObservableObject {
    @Published private(set) var list: [Download] = []
    var support = Support()
    /// Called with the finished file or folder. Returns the new model's id, or what went wrong.
    var finished: (URL) async -> Result<String,HubError> = { _ in .failure(HubError("")) }
    private let folder, root: URL
    private let hub: Hub
    private var awake: NSObjectProtocol?

    init(folder: URL = Locations.downloads,root: URL = Locations.models,hub: Hub = Hub()) {
        self.hub = hub
        self.folder = folder
        self.root = root
        let found = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        for old in found where old.lastPathComponent.hasPrefix(".discard-") { try? FileManager.default.removeItem(at:old) }
        for staging in found.sorted(by:{ $0.path < $1.path }) {
            guard let data = try? Data(contentsOf:staging.appendingPathComponent("download.json")),
                  let ticket = try? JSONDecoder().decode(Ticket.self,from:data), !ticket.files.isEmpty,
                  ticket.files.allSatisfy({ Hub.safe($0.path) }) else { continue }
            list.append(Download(ticket,staging,.paused,Delivery(ticket:ticket,staging:staging,root:root).received()))
        }
    }
    func item(_ version: String) -> Download? { list.first { $0.id == version } }

    func start(_ ticket: Ticket) {
        if let old = item(ticket.version) {
            if old.unfinished { resume(old); return }
            list.removeAll { $0 === old }
        }
        let name = SHA256.hash(data:Data(ticket.version.utf8)).prefix(8).map { String(format:"%02x",$0) }.joined()
        let staging = folder.appendingPathComponent(name)
        let item = Download(ticket,staging,.waiting,0)
        list.append(item)
        do {
            try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:true)
            try JSONEncoder().encode(ticket).write(to:staging.appendingPathComponent("download.json"),options:.atomic)
        } catch { item.still(.failed("Couldn’t start. \(error.localizedDescription)")); return }
        advance()
    }
    func resume(_ item: Download) {
        guard !item.active, item.unfinished else { return }
        item.still(.waiting)
        advance()
    }
    func pause(_ item: Download) {
        guard item.active || item.state == .waiting else { return }
        item.run += 1
        item.task?.cancel()
        item.still(.paused)
        advance()
    }
    /// Takes a download off the list and discards what had arrived. Finished models are not touched.
    func remove(_ item: Download) {
        let task = item.task, staging = item.staging, discard = item.unfinished
        item.run += 1
        task?.cancel()
        list.removeAll { $0 === item }
        if discard {
            // Out of the way first, so the same model can be started again at once.
            let old = staging.deletingLastPathComponent().appendingPathComponent(".discard-" + UUID().uuidString)
            try? FileManager.default.moveItem(at:staging,to:old)
            Task.detached {
                await task?.value
                try? FileManager.default.removeItem(at:old)
            }
        }
        advance()
    }

    private func advance() {
        let busy = list.contains { $0.active }
        if !busy, let next = list.first(where:{ $0.state == .waiting }) { begin(next) }
        let working = list.contains { $0.active }
        if working, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options:[.idleSystemSleepDisabled,.suddenTerminationDisabled],reason:"Downloading a model")
        } else if !working, let held = awake { ProcessInfo.processInfo.endActivity(held); awake = nil }
    }

    private func begin(_ item: Download) {
        item.still(.running)
        item.run += 1
        let run = item.run, before = item.task
        var delivery = Delivery(ticket:item.ticket,staging:item.staging,root:root)
        delivery.hub = hub
        delivery.hub.support = support
        let gate = Gate()
        item.task = Task { [weak self,delivery] in
            // A paused run may still be closing its file.
            await before?.value
            let result: Download.State
            do {
                let place = try await Task.detached { [delivery] in
                    try await delivery.run { step in
                        guard gate.passes(step) else { return }
                        Task { @MainActor in if item.run == run { item.note(step) } }
                    }
                }.cancelling()
                guard let self, item.run == run else { return }
                item.state = .checking
                switch await finished(place) {
                case .success(let id): result = .ready(id)
                case .failure(let problem): result = .failed(problem.text)
                }
                if case .ready = result { try? FileManager.default.removeItem(at:item.staging) }
            } catch {
                result = .failed(Hub.explain(error).text)
            }
            guard let self, item.run == run else { return }
            item.run += 1
            if case .ready = result { item.bytes = item.total }
            item.still(result)
            advance()
        }
    }
}

private extension Task where Failure == Error {
    /// Waits for a detached task and passes cancellation on to it.
    func cancelling() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}

/// Lets a few progress reports a second through, and everything else.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func passes(_ step: Delivery.Step) -> Bool {
        guard case .bytes = step else { return true }
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(last) > 0.25 else { return false }
        last = Date()
        return true
    }
}
