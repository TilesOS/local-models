import Foundation

/// Data and Markdown checks. Built by checks/test_core.sh without the app's entry point.
@main struct CoreTests {
    static var failures = 0
    static func expect<T: Equatable>(_ a: T,_ b: T,_ name: String) {
        if a == b { print("ok   \(name)") } else { failures += 1; print("FAIL \(name)\n     got  \(a)\n     want \(b)") }
    }
    @MainActor static func main() throws {
        let list = Catalog.load(builtin:try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])),added:[
            ["id":"mine","name":"Mine","variant":"1B","engine":"MLX LM","family":"mlx","path":"/tmp/mine","size":"1 GiB","detail":"","runner":"mlx_lm","added":true],
            ["id":"flint","name":"Impostor","variant":"","engine":"","family":"mlx","path":"/x","size":"","detail":""],
            ["id":"broken"]])
        expect(list.count,10,"added models join the list, clashes and broken entries do not")
        expect(list.first { $0.id == "flint" }?.name,"Flint","built-in entries win")
        expect(list.filter { $0.name == "Qwen3.8" }.map(\.title),["Qwen3.8 · 6-bit","Qwen3.8 · 8-bit"],"same names are told apart")
        let bonsai = list.first { $0.id == "bonsai" }!, qwen = list.first { $0.id == "qwen4" }!

        // Settings from another version
        let old = Data(#"{"temp":0.2,"system":"Be brief.","custom":true,"topK":"many","retired":1}"#.utf8)
        let restored = Options.restore(old,for:bonsai)
        expect(restored.system,"Be brief.","older settings keep system instructions")
        expect(restored.temp,0.2,"older settings keep temperature")
        expect(restored.topK,40,"one bad field falls back alone")
        expect(restored.thinking,false,"a new field gets its default")
        expect(Options.restore(nil,for:qwen).topK,20,"model defaults apply")
        expect(Options.restore(Data(#"{"context":262144}"#.utf8),for:bonsai).context,32768,"context is limited to the model")
        expect(try JSONDecoder().decode(Options.self,from:JSONEncoder().encode(restored)),restored,"settings round trip")

        // Chats from version 1.0
        let id = UUID(), v1 = Data("""
        {"id":"\(id)","model":"bonsai","date":790000000,"turns":[{"id":"\(UUID())","role":"user","content":"Hi","partial":false},
        {"id":"\(UUID())","role":"assistant","content":"Hello","partial":false}]}
        """.utf8)
        let chat = try JSONDecoder().decode(Chat.self,from:v1)
        expect(chat.turns.map(\.content),["Hi","Hello"],"1.0 chats open")
        let bare = try JSONDecoder().decode(Chat.self,from:Data(#"{"id":"\#(id)","model":"x","turns":[{"role":"user"}]}"#.utf8))
        expect(bare.turns.count,1,"missing fields get defaults")

        // Context after Stop
        func user(_ t: String) -> Turn { Turn(role:"user",content:t) }
        func reply(_ t: String,_ o: String? = nil) -> Turn { Turn(role:"assistant",content:t,partial:o != nil,outcome:o) }
        func sent(_ turns: [Turn]) -> [String] { Chat(model:"bonsai",turns:turns).messages(system:"").map { "\($0["role"]!): \($0["content"]!)" } }
        expect(sent([user("codeword PLUM"),reply("Once","stopped"),user("what is it?"),reply("")]),
               ["user: codeword PLUM","assistant: Once","user: what is it?"],"a stopped reply stays in context")
        expect(sent([user("A"),reply("","stopped"),user("B"),reply("")]),["user: A","assistant: (The user stopped this reply before it began.)","user: B"],"stopped before any text, the question stays a separate turn")
        expect(sent([user("too long"),reply("","failed"),user("B"),reply("")]),["user: B"],"a failed request is left out")
        expect(Chat(model:"x",turns:[user("A"),reply("")]).messages(system:"S").first?["role"],"system","system instructions lead")

        // Greeting
        expect(Set(Greeting.all).count,Greeting.all.count,"greetings are all different")
        expect((0..<500).contains { _ in let g = Greeting.next(); return Greeting.next(after:g) == g },false,"a greeting never repeats straight away")

        // Groups
        let now = Date(), day = 86400.0
        let chats = [0,1,3,20].map { Chat(model:"x",date:now.addingTimeInterval(-Double($0)*day)) }
        expect(grouped(chats,now:now).map(\.title),["Today","Yesterday","Previous 7 days","Previous 30 days"],"sidebar groups")

        // Markdown
        let text = "## Title\nA **bold** line\nsecond\n\n- one\n  - two\n- [x] done\n1. first\n\n```swift\nlet a = 1 | 2\n\n# no\n```\n| A | B |\n|:-:|--:|\n| `x|y` | 2 |\n| 3 |\n\n---\n> quoted"
        let blocks = Markdown.parse(text)
        expect(blocks.count,5,"block count")
        if case .prose(let p) = blocks[0] {
            expect(p.map(\.text),["Title","A **bold** line\nsecond","one","two","done","first"],"prose text")
            expect(p.map(\.depth),[0,0,1,2,1,1],"list depth")
        } else { expect(0,1,"first block is prose") }
        expect(blocks[1],.code(language:"swift",text:"let a = 1 | 2\n\n# no"),"code keeps its text")
        expect(blocks[2],.table(header:["A","B"],alignment:[0,1],rows:[["`x|y`","2"],["3",""]]),"table")
        expect(blocks[3],.rule,"rule")
        expect(Markdown.parse("```py\nx = 1"),[.code(language:"py",text:"x = 1")],"unfinished code")
        expect(Markdown.inline("if a < b use List<String> & 2 * 3 * 4",size:15).string,"if a < b use List<String> & 2 * 3 * 4","plain symbols survive")
        expect(Markdown.inline("**b** `c` ~~d~~",size:15).string,"b c d","inline marks are removed")
        let link = Markdown.inline("[x](file:///etc/passwd) [y](https://example.com)",size:15)
        var links: [String] = []
        link.enumerateAttribute(.link,in:NSRange(location:0,length:link.length)) { v,_,_ in if let u = v as? URL { links.append(u.absoluteString) } }
        expect(links,["https://example.com"],"only web and mail links open")
        var crashes = 0
        for n in 0...text.count { crashes += Markdown.parse(String(text.prefix(n))).isEmpty && n > 3 ? 1 : 0 }
        expect(crashes,0,"every prefix renders")
        let tricky = text + "\n\n~~~\nopen | fence\n~~~\r\nCafé 👩‍👩‍👧 | x\n|-|-|\n| é | 1 |\nafter\n\n* a\n\n  b\n\n    - c\n> q\n> r\n\n***\n1) z\n\n```\nnever closed\n| a | b |\n|-|-|\n"
        for step in [1,3,17] {
            var place = Markdown.Place(), wrong = 0, end = tricky.startIndex
            while end < tricky.endIndex {
                end = tricky.index(end,offsetBy:step,limitedBy:tricky.endIndex) ?? tricky.endIndex
                let part = String(tricky[..<end])
                if Markdown.parse(part,from:&place) != Markdown.parse(part) { wrong += 1 }
            }
            expect(wrong,0,"reading on from \(step) more characters matches a full read")
        }
        let long = String(repeating:text+"\n\n",count:120), start = Date()
        _ = Markdown.parse(long)
        let ms = Date().timeIntervalSince(start)*1000
        print("     parsed \(long.count) characters in \(Int(ms)) ms")
        expect(ms < 400,true,"long replies parse quickly")
        // Hugging Face
        expect(["Qwen3.8-27B-MLX-6bit","Qwen3.8-27B-GGUF","Ternary-Bonsai-27B-mlx-2bit","gemma-4-31B-it-MLX-6bit"].map(Quant.base),
               ["Qwen3.8-27B","Qwen3.8-27B","Ternary-Bonsai-27B","gemma-4-31B-it"],"one model from several repositories")
        expect(["Qwen3.8-27B-UD-Q4_K_XL","Bonsai-PTQ1_0","gpt-oss-20b-MXFP4","Qwen3-8B"].map { Quant.label($0) ?? "none" },
               ["UD-Q4_K_XL","PTQ1_0","MXFP4","none"],"quantization labels")
        expect(["Qwen3.8-27B-UD-Q4_K_XL","x-BF16","m-1bit","nvfp4-x-NVFP4"].map { Quant.bits($0) ?? 0 },[4,16,1,4],"bits")
        expect(["gemma-4-31B-it","gpt-oss-20b","granite-4.2-8b"].map(Quant.title),["Gemma 4 31B IT","gpt-oss 20B","Granite 4.2 8B"],"titles")
        expect(["a/b.gguf","../b","/b","a/../b","a//b",".git/x",""].map(Hub.safe),[true,false,false,false,false,false,false],"unsafe paths")
        expect(Hub.terms(" https://huggingface.co/unsloth/Qwen3-GGUF?x=1 ").author ?? "","unsloth","pasted address, publisher")
        expect(Hub.terms("https://huggingface.co/unsloth/Qwen3-GGUF?x=1").text,"Qwen3-GGUF","pasted address, model")
        expect(Hub.terms("qwen 27b").text,"qwen 27b","plain words")
        func repo(_ id: String,_ extra: [String:Any]) -> Repo {
            Repo(["id":id,"sha":"abc","downloads":5,"gguf":["architecture":"llama","chat_template":"x"]].merging(extra) { $1 })!
        }
        let gib: Int64 = 1 << 30, mac = Machine(memory:48*gib,budget:37*gib)
        func file(_ path: String,_ gibs: Double) -> HubFile { HubFile(path:path,size:Int64(gibs*Double(gib))) }
        let big = repo("a/Qwen3.8-27B-GGUF",[:])
        let offers = Version.gguf(big,[file("Qwen3.8-27B-Q4_K_M.gguf",15.4),file("Qwen3.8-27B-Q8_0.gguf",27),file("Qwen3.8-27B-BF16/x-BF16-00001-of-00002.gguf",46),
                                     file("Qwen3.8-27B-BF16/x-BF16-00002-of-00002.gguf",4),file("MTP/mtp-Qwen3.8-27B-Q4_0.gguf",1.3),file("mmproj-BF16.gguf",0.9),
                                     file("Qwen3.8-27B-Q5_1.gguf",1.8),file("Qwen3.8-27B-Q6_K-00001-of-00002.gguf",20),file("README.md",0)])
        expect(offers.map(\.label),["Q4_K_M","Q8_0","BF16"],"helpers, tiny files and missing parts are left out")
        expect(offers.last?.files.count ?? 0,2,"split files are one version")
        expect(offers.map { mac.fit($0.size) },[Fit.well,.well,.large],"fit")
        expect(Version.suggested(offers,Support(),mac)?.label ?? "none","Q4_K_M","suggests a comfortable size")
        expect(Version.suggested(offers,Support(),Machine(memory:16*gib,budget:11*gib))?.label ?? "none","none","nothing fits a small Mac")
        expect(Version.suggested(offers,Support(llama:["other"]),mac) == nil,true,"unsupported models are never suggested")
        let native = Version.gguf(repo("p/Bonsai-8B-gguf",[:]),[file("Bonsai-8B-F16.gguf",15),file("Bonsai-8B-Q2_0.gguf",2),file("Bonsai-8B-PQ2_0.gguf",1.9)])
        expect(Version.suggested(native,Support(formats:["q2"]),mac)?.label ?? "none","Q2_0","readable low-bit version over full precision")
        let mlx = repo("a/Qwen3.8-27B-MLX-4bit",["gguf":NSNull(),"tags":["mlx"],"config":["model_type":"qwen3_5","chat_template_jinja":"x"],"safetensors":["totalFileSize":15*gib]])
        let joined = Listing.group([big,mlx,repo("a/Qwen3.8-27B-DFlash-GGUF",[:]),repo("a/pic-GGUF",["pipeline_tag":"text-to-image"])])
        expect(joined.map(\.title),["Qwen3.8 27B"],"formats join, helpers and image models are hidden")
        expect(Version.suggested(joined[0].ready + offers,Support(),mac)?.engine == .mlx,true,"MLX first at the same quality")
        expect(repo("a/b",["gated":"manual"]).gated,true,"gated")
        expect(repo("a/b",["gated":false]).gated,false,"not gated")
        expect(Repo(["id":"a/../b"]) == nil,true,"odd ids are refused")
        var gguf = Data("GGUF".utf8) + Data([3,0,0,0]) + Data(count:16)
        func put(_ s: String) { gguf += withUnsafeBytes(of:UInt64(s.utf8.count).littleEndian) { Data($0) } + Data(s.utf8) }
        put("general.version"); gguf += Data([4,0,0,0,9,0,0,0]); put("general.architecture"); gguf += Data([8,0,0,0]); put("qwen35")
        expect(Hub.architecture(gguf) ?? "none","qwen35","architecture from the file itself")
        expect((0..<gguf.count).allSatisfy { Hub.architecture(gguf.prefix($0)) == nil },true,"cut-off headers are refused")
        print(failures == 0 ? "All passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
