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
        let long = String(repeating:text+"\n\n",count:120), start = Date()
        _ = Markdown.parse(long)
        let ms = Date().timeIntervalSince(start)*1000
        print("     parsed \(long.count) characters in \(Int(ms)) ms")
        expect(ms < 400,true,"long replies parse quickly")
        print(failures == 0 ? "All passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
