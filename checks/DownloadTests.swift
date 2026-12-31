import Foundation

@main
struct DownloadTests {
    static func main() async throws {
        setvbuf(stdout,nil,_IOLBF,0)
        var failures = 0
        func expect<T: Equatable>(_ got: T,_ want: T,_ name: String) {
            if got == want { print("ok   \(name)") } else { failures += 1; print("FAIL \(name): got \(got), wanted \(want)") }
        }
        let host = URL(string:"http://127.0.0.1:" + CommandLine.arguments[1])!
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        var hub = Hub()
        hub.host = host
        struct Item: Decodable { let path: String; let size: Int64; let sha256: String }
        let list = try JSONDecoder().decode([Item].self,from:try await URLSession.shared.data(from:host.appendingPathComponent("files")).0)
        let files = list.map { HubFile(path:$0.path,size:$0.size,sha256:$0.sha256) }
        let total = files.reduce(0) { $0 + $1.size }
        func ticket(_ mode: String) -> Ticket { Ticket(repo:"o/" + mode,revision:"r",title:mode,detail:"",engine:.mlx,
                                                         files:mode == "code" ? files.map { HubFile(path:$0.path,size:$0.size) } : files,version:"o/" + mode) }
        func delivery(_ mode: String) -> Delivery {
            Delivery(ticket:ticket(mode),staging:base.appendingPathComponent("s-" + mode),root:base,hub:hub,waits:[0.05,0.05,0.05])
        }
        func outcome(_ mode: String) async -> String {
            do { return try await delivery(mode).run { _ in }.path.replacingOccurrences(of:base.path,with:"") } catch { return Hub.explain(error).text }
        }
        func seen() async throws -> [[String?]] {
            let data = try await URLSession.shared.data(from:host.appendingPathComponent("seen")).0
            return ((try JSONSerialization.jsonObject(with:data) as? [String:Any])?["requests"] as? [[Any]] ?? []).map { $0.map { $0 as? String } }
        }
        func whole(_ mode: String) -> Bool {
            files.allSatisfy { (try? Disk.matches(base.appendingPathComponent("MLX/o/\(mode)/\($0.path)"),$0)) == true }
        }

        expect(await outcome("plain"),"/MLX/o/plain","plain download")
        expect(whole("plain"),true,"every file matches its hash")
        _ = try await seen()
        expect(await outcome("plain"),"/MLX/o/plain","running it again")
        expect(try await seen().count,0,"downloads nothing twice")

        expect(await outcome("drops"),"/MLX/o/drops","dropped connections recover")
        expect(whole("drops"),true,"the pieces join up exactly")
        let ranges = try await seen().compactMap { $0[1] }
        expect(ranges.count >= 3,true,"each retry carries on from where it stopped")

        expect((await outcome("damaged")).hasSuffix("arrived damaged twice. Try again later."),true,"damaged files are refused")
        expect(FileManager.default.fileExists(atPath:base.appendingPathComponent("MLX/o/damaged").path),false,"nothing damaged reaches the library")
        expect((await outcome("gated")).contains("account"),true,"gated")
        expect((await outcome("gone")).contains("no longer"),true,"missing")
        _ = try await seen()
        expect((await outcome("code")).contains("its own Python code"),true,"models that run code are refused")
        expect(try await seen().contains(where:{ $0[0] == "model.safetensors" }),false,"weights wait for the config")
        hub.host = URL(string:"http://127.0.0.1:9")!
        expect((await outcome("dead")).contains("dropped"),true,"gives up after several tries")
        hub.host = host

        for mode in ["slow","norange","redirect"] {
            let d = delivery(mode)
            let task = Task { try await d.run { _ in } }
            while d.received() < 6 << 20 { try await Task.sleep(for:.milliseconds(5)) }
            task.cancel()
            _ = try? await task.value
            let kept = d.received()
            expect(kept > 5 << 20 && kept < total,true,"\(mode): stopping keeps what arrived")
            _ = try await seen()
            expect(await outcome(mode),"/MLX/o/\(mode)","\(mode): finishes later")
            expect(whole(mode),true,"\(mode): exact")
            expect(try await seen().compactMap { $0[1] }.first ?? "none","bytes=\(kept - files[0].size)-","\(mode): asks only for the rest")
        }

        // The list
        let folder = base.appendingPathComponent("list"), root = base.appendingPathComponent("lib")
        let downloads = Downloads(folder:folder,root:root,hub:hub)
        downloads.finished = { .success($0.lastPathComponent) }
        func wait(_ item: Download,_ seconds: Double = 10,_ test: @MainActor @escaping (Download) -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if test(item) { return true }; try? await Task.sleep(for:.milliseconds(10)) }
            return false
        }
        downloads.start(ticket("slow")); downloads.start(ticket("plain"))
        let a = downloads.item("o/slow")!, b = downloads.item("o/plain")!
        expect(b.state,.waiting,"the second one waits")
        expect(await wait(a) { $0.bytes > 5 << 20 },true,"progress is reported")
        downloads.pause(a)
        expect(a.state,.paused,"pause")
        expect(await wait(b) { $0.state == .ready("plain") },true,"the next one goes ahead")
        let held = a.bytes
        try await Task.sleep(for:.milliseconds(200))
        expect(a.bytes,held,"a paused download stays put")
        let again = Downloads(folder:folder,root:root,hub:hub)
        expect(again.list.map(\.id),["o/slow"],"only unfinished ones survive a restart")
        expect(again.list.first?.state,.paused,"and come back paused")
        expect((again.list.first?.bytes ?? 0) >= held,true,"with their progress")
        downloads.resume(a); downloads.pause(a); downloads.resume(a); downloads.resume(a)
        expect(await wait(a) { $0.state == .ready("slow") },true,"quick pause and resume still finishes")
        expect(a.bytes,total,"and counts every byte")
        downloads.start(ticket("norange"))
        let c = downloads.item("o/norange")!
        expect(await wait(c) { $0.bytes > 1 << 20 },true,"a third starts")
        downloads.remove(c)
        expect(downloads.item("o/norange") == nil,true,"cancel takes it off the list")
        try await Task.sleep(for:.milliseconds(300))
        expect(try FileManager.default.contentsOfDirectory(atPath:folder.path),[],"and clears what had arrived")
        downloads.start(ticket("norange"))
        let d = downloads.item("o/norange")!
        expect(await wait(d) { $0.bytes > 1 << 20 },true,"it can be started again")
        downloads.pause(d)
        try await Task.sleep(for:.milliseconds(200))
        downloads.remove(d)
        try await Task.sleep(for:.milliseconds(300))
        expect(try FileManager.default.contentsOfDirectory(atPath:folder.path),[],"cancelling a paused one clears it too")
        print(failures == 0 ? "All passed" : "\(failures) failed")
        try? FileManager.default.removeItem(at:base)
        exit(failures == 0 ? 0 : 1)
    }
}
