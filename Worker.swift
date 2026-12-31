import Foundation

struct WorkerEvent: Decodable {
    let kind, text: String
    var bytes: Int64?
    var tokens: Int?
    var tps, prefill: Double?
    var stats: Stats?
}

/// One Python process per loaded model. Closing its input makes it release everything and exit.
final class Worker {
    private let task = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writes = DispatchQueue(label:"local.models.input")
    private let receive: (WorkerEvent) -> Void

    init(_ model: Model,options: Options,receive: @escaping (WorkerEvent) -> Void,ended: @escaping (Int32) -> Void) throws {
        self.receive = receive
        task.executableURL = Locations.runtime
        task.arguments = ["-I","-B","-u",Locations.resources.appendingPathComponent("worker.py").path,model.id,
                          String(decoding:try options.arguments(),as:UTF8.self)]
        task.environment = Locations.environment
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

    private func write(_ object: [String:Any]) throws {
        var payload = try JSONSerialization.data(withJSONObject:object)
        payload.append(10)
        writes.async { [self,payload] in
            do { try input.fileHandleForWriting.write(contentsOf:payload) }
            catch { DispatchQueue.main.async { self.receive(WorkerEvent(kind:"error",text:error.localizedDescription)) } }
        }
    }
    func ask(_ number: Int,_ messages: [[String:String]],_ options: Options) throws {
        try write(["id":number,"messages":messages,"options":try JSONSerialization.jsonObject(with:options.arguments())])
    }
    func cancel(_ number: Int) { try? write(["cancel":number]) }
    func stop() { writes.async { [self] in try? input.fileHandleForWriting.close() } }
}

/// Runs a bundled helper script and returns its JSON.
func runHelper(_ script: String,_ arguments: [String],path: String? = nil,done: @escaping (Data?,Int32) -> Void) {
    let process = Process(), output = Pipe()
    process.executableURL = Locations.runtime
    process.arguments = ["-I","-B",Locations.resources.appendingPathComponent(script).path] + arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    process.environment = Locations.environment.merging(path.map { ["PATH":$0] } ?? [:]) { $1 }
    do { try process.run() } catch { done(nil,-1); return }
    DispatchQueue.global(qos:.utility).async {
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let status = process.terminationStatus
        DispatchQueue.main.async { done(data,status) }
    }
}
