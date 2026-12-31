import SwiftUI
import AppKit

extension Family {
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
                    Text("\(model.title) settings").font(.title2.weight(.semibold))
                    Text("Saved for this model on this Mac.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(20)
            Divider()
            Form {
                Section("System instructions") {
                    TextField("System instructions",text:$values.system,prompt:Text("Optional. Sent with every chat that uses this model."),axis:.vertical)
                        .labelsHidden().lineLimit(3...8)
                }
                Section("Replies") {
                    if model.canToggleThinking { Toggle("Think before answering",isOn:$values.thinking) }
                    if let efforts = model.efforts, values.thinking || !model.canToggleThinking {
                        Picker("Thinking effort",selection:$values.effort) {
                            ForEach(efforts,id:\.self) { Text($0 == "xhigh" ? "Extra high" : $0.capitalized).tag($0) }
                        }
                    }
                    Picker("Context length",selection:$values.context) {
                        ForEach(contexts,id:\.self) { n in
                            Text("\(n.formatted()) tokens").tag(n)
                        }
                    }.onChange(of:values.context) { _,n in values.limit = min(values.limit,n/2) }
                    Picker("Maximum reply",selection:$values.limit) {
                        ForEach([128,256,512,1024,2048,4096,8192].filter { $0<values.context },id:\.self) { n in
                            Text("\(n.formatted()) tokens").tag(n)
                        }
                    }
                }
                Section("Sampling") {
                    Toggle("Customize sampling",isOn:$values.custom)
                    if values.custom {
                        slider("Temperature",value:$values.temp,range:0...2)
                        slider("Top P",value:$values.topP,range:0.01...1)
                        Stepper(value:$values.topK,in:1...200) { LabeledContent("Top K",value:"\(values.topK)") }
                        Text("Lower temperatures favor predictable answers. Top P and Top K limit which tokens the model can choose.").font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle("Use a fixed seed",isOn:Binding(get:{values.seed>=0},set:{values.seed = $0 ? 42 : -1}))
                    if values.seed >= 0 {
                        TextField("Seed",value:$values.seed,format:.number.grouping(.never)).multilineTextAlignment(.trailing)
                    }
                }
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
                        Text("Install more versions from Runtimes in the sidebar.").font(.callout).foregroundStyle(.secondary)
                    }
                    controls
                }
            }.formStyle(.grouped)
            Divider()
            if lib.needsReload(values) {
                Text("These changes need a reload. Saving unloads the model, and your next message loads it again.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,17).padding(.top,12)
            }
            HStack {
                Button("Reset Defaults") { values = Options(model) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lib.needsReload(values) ? "Save and Unload" : "Save") {
                    lib.apply(values)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(values.seed < -1 || values.seed > 2147483647)
            }.padding(17)
        }.frame(width:545,height:620)
    }

    private var contexts: [Int] {
        var sizes = [4096,8192,16384,32768,65536,131072,262144].filter { $0 <= model.longest }
        if !sizes.contains(values.context) { sizes.append(values.context) }
        return sizes.sorted()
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
            if values.version == "original" { draftHelper }
            Stepper(value:$values.threads,in:0...20) { LabeledContent("CPU threads",value:values.threads == 0 ? "Auto" : String(values.threads)) }
        case .ollama:
            Text("Ollama serves one model locally. Context length controls its memory allocation. Pi uses its own chat settings.").font(.callout).foregroundStyle(.secondary)
        case .mlx:
            draftHelper
            Picker("Prefill batch size",selection:$values.batch) {
                ForEach([256,512,1024,2048,4096],id:\.self) { n in Text("\(n) tokens").tag(n) }
            }
            Picker("Quantize KV cache",selection:$values.kv) {
                Text("Off").tag(0); Text("8-bit").tag(8); Text("4-bit").tag(4)
            }
        }
    }
    @ViewBuilder private var draftHelper: some View {
        if model.helper != nil {
            Toggle("Draft helper",isOn:$values.helper)
            Text("A small model guesses ahead and this one checks each word. Replies are faster and use a little more memory.").font(.callout).foregroundStyle(.secondary)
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
            Text("Runtimes").font(.title2.weight(.semibold))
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
                                else { notice = "Switch these models to another version first: " + users.map(\.title).joined(separator:", ") }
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
            Button("Show in Finder") { NSWorkspace.shared.open(path) }.buttonStyle(.plain).foregroundStyle(Ink.accent)
        }
    }

    func run(_ command:String,_ version:String?=nil) {
        action = command
        notice = command=="check" ? "Checking the publisher’s release feed…" : "Installing a separate copy. This may take a few minutes."
        runHelper("manage.py",[command,family.id] + (version.map { [$0] } ?? []),path:"/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin") { data,status in
            action = nil
            let result = data.flatMap { try? JSONDecoder().decode(Release.self,from:$0) }
            if let fault = result?.error {
                notice = "Couldn’t complete the \(command). \(fault.prefix(240))"
            } else if status != 0 || result?.version == nil {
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
}

/// Puts a downloaded model on the list. The weights stay where they are.
struct AddModel: View {
    @ObservedObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @Stored private var found: [Candidate] = []
    @Stored private var busy = true
    @Stored private var problem: String?

    struct Candidate: Identifiable {
        let entry: [String:Any]
        var id: String { entry["id"] as? String ?? "" }
        func text(_ key: String) -> String { entry[key] as? String ?? "" }
    }
    private var mine: [Model] { lib.models.filter { $0.added == true } }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            VStack(alignment:.leading,spacing:5) {
                Text("Add from this Mac").font(.title2.weight(.semibold))
                Text("Choose an MLX model folder or a GGUF file you’ve already downloaded. It stays where it is.")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("Found in your MLX library").font(.headline)
                    if found.isEmpty {
                        Text(busy ? "Looking…" : "Everything in Documents/Agents/MLX is already on your list.").foregroundStyle(.secondary)
                    }
                    ForEach(found) { item in
                        row(item.text("name"),[item.text("variant"),item.text("engine"),item.text("size")]) {
                            Button("Add") { add(item) }
                        }
                    }
                    if !mine.isEmpty {
                        Divider()
                        Text("Added by you").font(.headline)
                        ForEach(mine) { item in
                            row(item.title,[item.variant,item.engine,item.size]) {
                                Button("Remove") { lib.forget(item) }.disabled(item.id == lib.loaded?.id)
                                    .help(item.id == lib.loaded?.id ? "Unload it first" : "Take it off the list. The files stay on disk.")
                            }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if let problem {
                Label(problem,systemImage:"exclamationmark.triangle").foregroundStyle(Ink.warning).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button("Choose…",action:choose).disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width:520,height:430)
        .onAppear { helper(["scan"]) { found = $0 } }
    }
    private func row(_ name: String,_ details: [String],@ViewBuilder _ button: () -> some View) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:2) {
                Text(name).fontWeight(.medium)
                Text(details.filter { !$0.isEmpty }.joined(separator:" · ")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            button()
        }
    }
    private func add(_ item: Candidate) {
        lib.add(item.entry)
        found.removeAll { $0.id == item.id }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "Choose an MLX model folder or a .gguf file."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.directoryURL = Locations.library
        guard panel.runModal() == .OK, let url = panel.url else { return }
        helper(["inspect",url.path]) { if let item = $0.first { add(item) } }
    }
    private func helper(_ arguments: [String],done: @escaping ([Candidate]) -> Void) {
        busy = true
        problem = nil
        runHelper("catalog.py",arguments) { data,_ in
            busy = false
            let reply = data.flatMap { (try? JSONSerialization.jsonObject(with:$0)) as? [String:Any] }
            if let list = reply?["models"] as? [[String:Any]] { done(list.map(Candidate.init)) }
            else { problem = reply?["error"] as? String ?? "The model checker didn’t start. Check Documents access in System Settings." }
        }
    }
}
