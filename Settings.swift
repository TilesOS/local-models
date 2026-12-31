import SwiftUI
import AppKit

enum Family: String, CaseIterable, Identifiable {
    case rec, ollama, llama, mlx
    var id: String { rawValue }
    var name: String {
        switch self {
        case .rec: return "rec"
        case .ollama: return "Ollama"
        case .llama: return "llama.cpp"
        case .mlx: return "MLX"
        }
    }
    var original: String {
        switch self {
        case .rec: return "0.1.1"
        case .ollama: return "0.40.17-rc4"
        case .llama: return "b12992"
        case .mlx: return "0.33.0 / 0.32.3.dev9 / 0.8.1"
        }
    }
    var note: String {
        switch self {
        case .rec: return "Flint’s tuned profiles use the original build. Additional versions run stock rec and may fetch their own runtime files."
        case .ollama: return "Inkling uses the bundled Ollama by default. A new release must support its NVFP4 checkpoint and MLX runner."
        case .llama: return "Qwen4 uses numbered Apple Silicon builds, which may be prereleases. The launcher keeps lazy loading and the vision projector."
        case .mlx: return "Versions are MLX / MLX LM / MLX VLM. Public packages can differ from the original development builds. Check Bonsai and Muse compatibility before relying on a new version."
        }
    }
    var directory: URL { Locations.agents.appendingPathComponent("Local Models/versions/\(rawValue)") }
    var originals: URL {
        switch self {
        case .rec: return Locations.agents.appendingPathComponent("Flint/bin")
        case .llama: return Locations.agents.appendingPathComponent("Qwen/runtime")
        case .ollama: return Locations.agents.appendingPathComponent("Inkling/runtime")
        case .mlx: return Locations.agents.appendingPathComponent("Local Models/runtime")
        }
    }
    var versions: [String] {
        let contents = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? []
        return contents.filter { FileManager.default.fileExists(atPath:$0.appendingPathComponent("installed.json").path) }
            .map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
    }
}

extension Model {
    var family: Family {
        switch id { case "inkling":return .ollama; case "flint":return .rec; case "qwen4":return .llama; default:return .mlx }
    }
}

struct Options: Codable {
    var version = "original"
    var context = 32768
    var limit = 4096
    var profile = "prefill"
    var flash = "auto"
    var cache = "f16"
    var threads = 0
    var batch = 2048
    var kv = 0
    var helper = true
    var effort = "low"
    var custom = false
    var temp = 0.65
    var topP = 0.95
    var topK = 40
    var seed = -1
    var system = ""

    init(_ model: Model) {
        if model.id == "flint" { context = 262144 }
        if model.id == "qwen4" { temp = 1; topK = 20 }
        if model.id == "muse" { temp = 0; topK = 64 }
    }
    static func read(_ model: Model) -> Self {
        guard let data = UserDefaults.standard.data(forKey:"options."+model.id),
              let saved = try? JSONDecoder().decode(Self.self,from:data) else { return Self(model) }
        return saved
    }
    func write(for model: Model) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self),forKey:"options."+model.id)
    }
    func arguments() throws -> String {
        var settings = self
        settings.system = "" // System prompts belong in the message pipe, never the process list.
        return String(decoding:try JSONEncoder().encode(settings),as:UTF8.self)
    }
    var displayVersion: String { version.replacingOccurrences(of:"_",with:" / ") }
}

struct ModelSettings: View {
    @ObservedObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @Stored var values: Options
    var model: Model { lib.model }
    init(lib: Library) {
        self.lib = lib
        _values = Stored(initialValue:lib.options)
    }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text("\(model.label) settings").font(.title2.weight(.semibold))
                    Text("Saved for this model on this Mac. Changes apply on the next load.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(20)
            Divider()
            Form {
                Section("Runtime") {
                    Picker("Version",selection:$values.version) {
                        Text("Original · \(model.family.original)").tag("original")
                        ForEach(model.family.versions,id:\.self) { version in
                            Text(version.replacingOccurrences(of:"_",with:" / ")).tag(version)
                        }
                    }.onChange(of:values.version) { _,value in
                        if model.family == .rec { values.profile = value=="original" ? "prefill" : "stock" }
                    }
                    if model.family.versions.isEmpty {
                        Text("Additional versions can be installed from Runtimes in the sidebar.").font(.callout).foregroundStyle(.secondary)
                    }
                    controls
                }
                Section("Conversation") {
                    Picker("Context length",selection:$values.context) {
                        ForEach(model.id=="flint" ? [4096,8192,16384,32768,65536,131072,262144] : [4096,8192,16384,32768],id:\.self) { n in
                            Text("\(n.formatted()) tokens").tag(n)
                        }
                    }.onChange(of:values.context) { _,n in values.limit = min(values.limit,n/2) }
                    Picker("Maximum reply",selection:$values.limit) {
                        ForEach([128,256,512,1024,2048,4096,8192].filter { $0<values.context },id:\.self) { n in
                            Text("\(n.formatted()) tokens").tag(n)
                        }
                    }
                    VStack(alignment:.leading,spacing:6) {
                        Text("System instructions")
                        TextField("Optional instructions for each chat with this model",text:$values.system,axis:.vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(2...5)
                    }
                }
                Section("Generation") {
                    Toggle("Customize sampling",isOn:$values.custom)
                    if values.custom {
                        slider("Temperature",value:$values.temp,range:0...2)
                        slider("Top P",value:$values.topP,range:0.01...1)
                        Stepper("Top K     \(values.topK)",value:$values.topK,in:1...200)
                        Text("Lower temperatures favor predictable answers. Top P and Top K limit which tokens the model can choose.").font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle("Use a fixed seed",isOn:Binding(get:{values.seed>=0},set:{values.seed = $0 ? 42 : -1}))
                    if values.seed >= 0 {
                        TextField("Seed",value:$values.seed,format:.number.grouping(.never)).multilineTextAlignment(.trailing)
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("Reset Defaults") { values = Options(model) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lib.phase == .ready ? "Save & Unload" : "Save Settings") {
                    lib.unload()
                    values.write(for:model)
                    lib.options = values
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(values.seed < -1 || values.seed > 2147483647)
            }.padding(17)
        }.frame(width:545,height:620)
    }

    func slider(_ name:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        HStack {
            Text(name).frame(width:100,alignment:.leading)
            Slider(value:value,in:range,step:0.01).accessibilityLabel(name)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(2)))).monospacedDigit().frame(width:44)
        }
    }

    @ViewBuilder var controls: some View {
        switch model.family {
        case .rec:
            Picker("Flint profile",selection:$values.profile) {
                Text("Selective prefill").tag("prefill")
                Text("Decode").tag("decode")
                Text("Stock").tag("stock")
            }.disabled(values.version != "original")
            Text(values.version == "original" ? "Prefill is tuned for your M5 Pro. Decode also changes attention cache reads." : "Additional builds use stock rec.").font(.callout).foregroundStyle(.secondary)
        case .llama:
            Picker("Flash attention",selection:$values.flash) {
                Text("Auto").tag("auto"); Text("On").tag("on"); Text("Off").tag("off")
            }.onChange(of:values.flash) { _,v in if v != "on" { values.cache = "f16" } }
            Picker("Key and value cache",selection:$values.cache) {
                Text("F16").tag("f16"); Text("Q8 · Flash attention on").tag("q8_0")
            }.onChange(of:values.cache) { _,v in if v == "q8_0" { values.flash = "on" } }
            Stepper("CPU threads     \(values.threads == 0 ? "Auto" : String(values.threads))",value:$values.threads,in:0...20)
        case .ollama:
            Text("Ollama serves one model locally. Context length controls its memory allocation. Pi uses its own chat settings.").font(.callout).foregroundStyle(.secondary)
        case .mlx:
            if model.id == "muse" {
                Toggle("Use DFlash assistant (5.2 GiB on disk)",isOn:$values.helper)
                Picker("Reasoning effort",selection:$values.effort) {
                    Text("Low").tag("low"); Text("Medium").tag("medium")
                    Text("High").tag("high"); Text("Extra high").tag("xhigh")
                }
            } else {
                Picker("Prefill batch size",selection:$values.batch) {
                    ForEach([256,512,1024,2048,4096],id:\.self) { n in Text("\(n) tokens").tag(n) }
                }
                Picker("Quantize KV cache",selection:$values.kv) {
                    Text("Off").tag(0); Text("8-bit").tag(8); Text("4-bit").tag(4)
                }
            }
        }
    }
}

struct Release: Codable {
    var version: String?
    var error: String?
    var size: Int64?
}

struct RuntimeManager: View {
    @Environment(\.dismiss) private var dismiss
    @Stored var family: Family
    let models: [Model]
    @Stored private var removing: String?
    @Stored private var remote: Release?
    @Stored private var action: String?
    @Stored private var notice = ""
    @Stored private var versions: [String] = []
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Runtimes").font(.title.weight(.semibold))
            Picker("Runtime",selection:$family) {
                ForEach(Family.allCases) { f in Text(f.name).tag(f) }
            }.labelsHidden().pickerStyle(.segmented).disabled(action != nil)
                .onChange(of:family,initial:true) { _,f in remote = nil; notice = ""; versions = f.versions }
            Text(family.note).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).frame(minHeight:50,alignment:.topLeading)
            Divider()
            Text("Installed").font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    installed("Original · " + family.original,path:family.originals)
                    ForEach(versions,id:\.self) { v in
                        HStack {
                            installed(v.replacingOccurrences(of:"_",with:" / "),path:family.directory.appendingPathComponent(v))
                            Button {
                                let users = models.filter { $0.family == family && Options.read($0).version == v }
                                if users.isEmpty { removing = v }
                                else { notice = "Switch these models to another version first: " + users.map(\.label).joined(separator:", ") }
                            } label: { Image(systemName:"trash") }.buttonStyle(.borderless)
                                .disabled(action != nil).help("Move this additional version to Trash")
                        }
                    }
                }
            }.frame(height:85)
            Text("Choose a version in each model’s settings. The original stays available for switching back.").font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Publisher release").font(.headline)
                Spacer()
                if action != nil { ProgressView().controlSize(.small) }
                Button("Check for Updates") { run("check") }.disabled(action != nil)
            }
            if let version = remote?.version {
                HStack {
                    Text(version.replacingOccurrences(of:"_",with:" / ")).monospacedDigit()
                    if let size = remote?.size { Text(ByteCountFormatter.string(fromByteCount:size,countStyle:.file)).foregroundStyle(.secondary) }
                    Spacer()
                    if version == family.original || versions.contains(version) {
                        Text("Installed").foregroundStyle(.secondary)
                    } else {
                        Button("Install Alongside") { run("install",version) }.disabled(action != nil)
                    }
                }
            }
            Text(notice.isEmpty ? "Checks contact GitHub or PyPI only when requested. Installing downloads runtime software without replacing model weights." : notice)
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(action != nil)
            }
        }.padding(24).frame(width:555,height:545).interactiveDismissDisabled(action != nil)
        .alert("Move this runtime to Trash?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),presenting:removing) { v in
            Button("Cancel",role:.cancel) {}
            Button("Move to Trash",role:.destructive) {
                do {
                    try FileManager.default.trashItem(at:family.directory.appendingPathComponent(v),resultingItemURL:nil)
                    versions = family.versions
                    notice = "Moved the additional version to Trash."
                } catch { notice = error.localizedDescription }
            }
        } message: { v in Text(family.name + " " + v.replacingOccurrences(of:"_",with:" / ")) }
    }

    func installed(_ name:String,path:URL) -> some View {
        HStack {
            Text(name).monospacedDigit()
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.open(path) }.buttonStyle(.link)
        }
    }

    func run(_ command:String,_ version:String?=nil) {
        action = command
        notice = command=="check" ? "Checking the publisher’s release feed…" : "Installing a separate copy. This may take a few minutes."
        let process = Process(), output = Pipe()
        process.executableURL = Locations.runtime
        process.arguments = ["-I","-B",Locations.resources.appendingPathComponent("manage.py").path,command,family.id] + (version.map { [$0] } ?? [])
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin","TMPDIR":NSTemporaryDirectory(),"USER":NSUserName()]
        do {
            try process.run()
            DispatchQueue.global(qos:.utility).async {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let result = try? JSONDecoder().decode(Release.self,from:data)
                DispatchQueue.main.async {
                    action = nil
                    if let fault = result?.error {
                        notice = "Couldn’t complete the \(command). \(fault.prefix(240))"
                    } else if process.terminationStatus != 0 || result?.version == nil {
                        notice = "The runtime helper exited. Check your connection and try again."
                    } else if command == "check" {
                        remote = result
                        notice = family == .mlx ? "These are public package versions. They may be older than individual bundled components." : "The installer verifies the downloaded file against the publisher’s SHA-256 digest."
                    } else {
                        versions = family.versions
                        notice = "Installation finished. Select this version in Model Settings to try it."
                    }
                }
            }
        } catch { action = nil; notice = error.localizedDescription }
    }
}
