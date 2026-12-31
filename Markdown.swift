import AppKit
import SwiftUI

/// The command line tools have no plugin for the State macro, so use the property wrapper by name.
typealias Stored<Value> = SwiftUI.State<Value>

// MARK: Parsing

struct Prose: Equatable {
    enum Kind: Equatable { case paragraph, heading(Int), item(marker:String) }
    var kind: Kind
    var text: String
    var depth = 0
    var quoted = false
}

enum Block: Equatable {
    case prose([Prose])
    case code(language:String,text:String)
    case table(header:[String],alignment:[Int],rows:[[String]])  // -1 left, 0 center, 1 right
    case rule
}

/// The Markdown that chat models write. Safe on half-finished text: an unclosed fence is a code block so far.
enum Markdown {
    private static func match(_ pattern: String,_ line: String) -> [String]? {
        guard let regex = cached(pattern), let m = regex.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at:$0),in:line).map { String(line[$0]) } ?? "" }
    }
    private static var patterns: [String:NSRegularExpression] = [:]
    private static let lock = NSLock()
    private static func cached(_ pattern: String) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        if let r = patterns[pattern] { return r }
        let r = try? NSRegularExpression(pattern:pattern)
        patterns[pattern] = r
        return r
    }

    static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in:.whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        var cells = [""], code = false, escaped = false
        for ch in text {
            if escaped { if ch != "|" { cells[cells.count-1].append("\\") }; cells[cells.count-1].append(ch); escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "|" && !code { cells.append("") }
            else { if ch == "`" { code.toggle() }; cells[cells.count-1].append(ch) }
        }
        if cells.count > 1, cells.last!.trimmingCharacters(in:.whitespaces).isEmpty { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in:.whitespaces) }
    }

    /// Where parsing had got to at the start of a line. A growing reply carries on from here.
    struct Place {
        fileprivate var blocks: [Block] = [], prose: [Prose] = [], open = false, indents: [Int] = []
        /// The text before this place, in UTF-8 bytes.
        fileprivate(set) var length = 0
    }
    static func parse(_ source: String) -> [Block] {
        var place = Place()
        return parse(source,from:&place)
    }
    /// `place` must come from an earlier version of the same text that `source` begins with.
    static func parse(_ source: String,from place: inout Place) -> [Block] {
        var blocks = place.blocks, prose = place.prose, open = place.open, indents = place.indents
        func close() { if !prose.isEmpty { blocks.append(.prose(prose)); prose = [] }; open = false }
        let rest = place.length == 0 ? source : String(decoding:source.utf8.dropFirst(place.length),as:UTF8.self)
        // Splitting before tidying keeps the byte count true to the source.
        let raw = rest.utf8.split(separator:10,omittingEmptySubsequences:false)
        let lines = raw.map { String(decoding:$0.last == 13 ? $0.dropLast() : $0,as:UTF8.self) }
        var i = 0, counted = 0, length = place.length
        while i < lines.count {
            // A table needs the line after it, and the last line may still be growing.
            if i+2 < lines.count {
                while counted < i { length += raw[counted].count+1; counted += 1 }
                place = Place(blocks:blocks,prose:prose,open:open,indents:indents,length:length)
            }
            var line = lines[i].replacingOccurrences(of:"\t",with:"    ")
            i += 1
            if let fence = match(#"^( *)(`{3,}|~{3,})\s*([^`\s]*)[^`]*$"#,line) {
                close()
                var body: [String] = []
                while i < lines.count {
                    let row = lines[i]; i += 1
                    let bare = row.trimmingCharacters(in:.whitespaces)
                    if bare.count >= fence[2].count, bare.allSatisfy({ $0 == fence[2].first }) { break }
                    body.append(String(row.dropFirst(min(fence[1].count,row.prefix { $0 == " " }.count))))
                }
                blocks.append(.code(language:fence[3],text:body.joined(separator:"\n")))
                continue
            }
            if line.trimmingCharacters(in:.whitespaces).isEmpty { open = false; continue }
            var quoted = false
            while let q = match(#"^ {0,3}> ?(.*)$"#,line) { quoted = true; line = q[1] }
            if quoted && line.isEmpty { open = false; continue }
            if let h = match(#"^ {0,3}(#{1,6}) +(.*?) *#* *$"#,line) {
                prose.append(Prose(kind:.heading(h[1].count),text:h[2],quoted:quoted)); open = false; indents = []
                continue
            }
            if match(#"^ {0,3}([-*_])( *\1){2,} *$"#,line) != nil { close(); indents = []; blocks.append(.rule); continue }
            if !quoted, line.contains("|"), i < lines.count, lines[i].contains("|"),
               match(#"^ *\|? *:?-+:? *(\| *:?-+:? *)*\|? *$"#,lines[i]) != nil {
                let header = cells(line), marks = cells(lines[i])
                if header.count == marks.count {
                    close(); indents = []; i += 1
                    var rows: [[String]] = []
                    while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in:.whitespaces).isEmpty {
                        let row = cells(lines[i]); i += 1
                        rows.append((0..<header.count).map { $0 < row.count ? row[$0] : "" })
                    }
                    let alignment = marks.map { $0.hasPrefix(":") && $0.hasSuffix(":") ? 0 : $0.hasSuffix(":") ? 1 : -1 }
                    blocks.append(.table(header:header,alignment:alignment,rows:rows))
                    continue
                }
            }
            let indent = line.prefix { $0 == " " }.count
            if let item = match(#"^ *([-*+]|\d{1,9}[.)]) +(.*)$"#,line) {
                while let last = indents.last, indent < last { indents.removeLast() }
                if indents.last.map({ indent > $0+1 }) ?? true { indents.append(indent) }
                var marker = item[1].first!.isNumber ? item[1] : "•", text = item[2]
                if let task = match(#"^\[([ xX])\] +(.*)$"#,text) { marker = task[1] == " " ? "☐" : "☑"; text = task[2] }
                prose.append(Prose(kind:.item(marker:marker),text:text,depth:indents.count,quoted:quoted))
                open = true
                continue
            }
            let text = line.trimmingCharacters(in:.whitespaces)
            if open, let last = prose.indices.last, prose[last].quoted == quoted {
                prose[last].text += "\n" + text
            } else {
                if indent < 2 { indents = [] }
                prose.append(Prose(kind:.paragraph,text:text,depth:indents.count,quoted:quoted))
                open = true
            }
        }
        close()
        return blocks
    }

    // MARK: Inline styles

    static func inline(_ text: String,size: CGFloat,weight: NSFont.Weight = .regular,color: NSColor = .labelColor) -> NSMutableAttributedString {
        let source = text.replacingOccurrences(of:#"<br\s*/?>"#,with:"\n",options:.regularExpression)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax:.inlineOnlyPreservingWhitespace,
                                                              failurePolicy:.returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown:source,options:options)) ?? AttributedString(source)
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = NSFont.systemFont(ofSize:size,weight:intent.contains(.stronglyEmphasized) ? max(weight,.semibold) : weight)
            var attributes: [NSAttributedString.Key:Any] = [.foregroundColor:color]
            if intent.contains(.code) {
                font = .monospacedSystemFont(ofSize:size*0.88,weight:.regular)
                attributes[.backgroundColor] = Ink.nsCode
            }
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font,toHaveTrait:.italicFontMask) }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = run.link, ["http","https","mailto"].contains(url.scheme?.lowercased() ?? "") { attributes[.link] = url }
            attributes[.font] = font
            result.append(NSAttributedString(string:String(parsed[run.range].characters),attributes:attributes))
        }
        return result
    }

    /// One piece per item. A piece depends only on its item, whether it is first, and the item after it.
    static func attributed(_ items: [Prose],from start: Int = 0,size: CGFloat,color: NSColor) -> [NSAttributedString] {
        var result: [NSAttributedString] = []
        for (i,item) in items.enumerated().dropFirst(start) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = size*0.28
            style.paragraphSpacing = size*0.7
            let step = size*1.5
            var inset = CGFloat(item.depth)*step + (item.quoted ? step*0.8 : 0)
            let line = NSMutableAttributedString()
            let ink = item.quoted ? NSColor.secondaryLabelColor : color
            switch item.kind {
            case .heading(let level):
                let scale: CGFloat = [1.4,1.25,1.12][min(level,3)-1]
                line.append(inline(item.text,size:size*scale,weight:.semibold,color:ink))
                style.paragraphSpacingBefore = i == 0 ? 0 : size*0.7
                style.paragraphSpacing = size*0.45
            case .paragraph:
                line.append(inline(item.text,size:size,color:ink))
            case .item(let marker):
                line.append(NSAttributedString(string:marker+"\t",attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:size,weight:.regular),
                                                                             .foregroundColor:NSColor.secondaryLabelColor]))
                line.append(inline(item.text,size:size,color:ink))
                if i+1 < items.count, case .item = items[i+1].kind { style.paragraphSpacing = size*0.32 }
                style.tabStops = [NSTextTab(textAlignment:.left,location:inset)]
                inset -= step
            }
            style.firstLineHeadIndent = inset
            if case .item = item.kind { style.headIndent = inset+step } else { style.headIndent = inset }
            if i == items.count-1 { style.paragraphSpacing = 0 } else { line.append(NSAttributedString(string:"\n",attributes:[.font:NSFont.systemFont(ofSize:size)])) }
            // Soft line breaks stay in the same paragraph so spacing falls between paragraphs only.
            let body = line.mutableString
            let inner = NSRange(location:0,length:max(0,body.length-(i == items.count-1 ? 0 : 1)))
            body.replaceOccurrences(of:"\n",with:"\u{2028}",range:inner)
            line.addAttribute(.paragraphStyle,value:style,range:NSRange(location:0,length:line.length))
            result.append(line)
        }
        return result
    }

    // MARK: Code colors

    private static let words = "abstract|and|as|assert|async|await|break|case|catch|class|const|continue|def|defer|del|do|elif|else|enum|except|export|extends|extension|false|False|finally|fn|for|from|func|function|global|guard|if|impl|import|in|interface|is|lambda|let|match|mut|new|nil|None|not|null|or|package|pass|private|protocol|pub|public|raise|return|self|static|struct|super|switch|this|throw|throws|trait|true|True|try|type|typeof|use|var|void|where|while|with|yield"
    static func code(_ text: String,language: String,size: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string:text,attributes:[.font:NSFont.monospacedSystemFont(ofSize:size,weight:.regular),
                                                                      .foregroundColor:NSColor.labelColor])
        let style = NSMutableParagraphStyle()
        style.lineSpacing = size*0.3
        result.addAttribute(.paragraphStyle,value:style,range:NSRange(location:0,length:result.length))
        let lang = language.lowercased()
        guard !["","text","txt","plaintext","markdown","md","output","console"].contains(lang), text.utf16.count < 60_000 else { return result }
        let hash = ["python","py","ruby","rb","sh","bash","zsh","shell","yaml","yml","toml","r","perl","dockerfile","makefile"].contains(lang)
        let sql = lang == "sql"
        let comment = hash ? #"#[^\n]*"# : sql ? #"--[^\n]*"# : ["html","xml","svg"].contains(lang) ? #"<!--[\s\S]*?-->"# : #"//[^\n]*|/\*[\s\S]*?\*/"#
        let string = #""""[\s\S]*?"""|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"#
        let keyword = sql ? #"(?i:\b(?:select|from|where|join|left|right|inner|outer|on|group|by|order|having|limit|insert|into|values|update|set|delete|create|table|as|and|or|not|null|with|union|case|when|then|else|end|distinct)\b)"# : #"\b(?:"# + words + #")\b"#
        // One pass, first match wins, so keywords inside strings and comments keep their color.
        guard let regex = cached("(\(string))|(\(comment))|(\(keyword))|(\\b\\d[\\w.]*\\b)") else { return result }
        let colors = [Ink.codeString,Ink.codeComment,Ink.codeKeyword,Ink.codeNumber]
        regex.enumerateMatches(in:text,range:NSRange(location:0,length:result.length)) { m,_,_ in
            guard let m, let group = (1...4).first(where:{ m.range(at:$0).location != NSNotFound }) else { return }
            result.addAttribute(.foregroundColor,value:colors[group-1],range:m.range)
        }
        return result
    }
}
private func max(_ a: NSFont.Weight,_ b: NSFont.Weight) -> NSFont.Weight { a.rawValue > b.rawValue ? a : b }

// MARK: Colors

/// Neutral surfaces with one accent. Everything adapts to light and dark.
enum Ink {
    static func pair(_ light: UInt32,_ dark: UInt32) -> NSColor {
        func color(_ v: UInt32) -> NSColor {
            NSColor(srgbRed:CGFloat(v>>16&255)/255,green:CGFloat(v>>8&255)/255,blue:CGFloat(v&255)/255,alpha:1)
        }
        return NSColor(name:nil) { $0.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? color(dark) : color(light) }
    }
    static let nsCode = pair(0xF1F2F1,0x2A2C2B)
    static let accent = Color(nsColor:pair(0x046B5C,0x45D1B8))
    static let onAccent = Color(nsColor:pair(0xFFFFFF,0x0B1F1B))
    static let warning = Color(nsColor:pair(0xA34A00,0xF5A54A))
    static let canvas = Color(nsColor:pair(0xFFFFFF,0x1E1F1F))
    static let field = Color(nsColor:pair(0xFFFFFF,0x292B2A))
    static let bubble = Color(nsColor:pair(0xF0F2F1,0x2E3130))
    static let code = Color(nsColor:pair(0xF7F8F7,0x181919))
    static let hairline = Color(nsColor:pair(0xDFE2E0,0x3A3D3C))
    static let codeString = pair(0x0B6E4F,0x8FD9A8)
    static let codeComment = pair(0x6A716E,0x8E9693)
    static let codeKeyword = pair(0x9A2C6E,0xF08CC4)
    static let codeNumber = pair(0x9A4B00,0xF2B26B)
}

// MARK: Views

private final class ReadingView: NSTextView {
    var wraps = true
    private var heights: [CGFloat:CGFloat] = [:]
    /// Layout asks about several widths before choosing one. The view's own container follows its frame,
    /// so a second one does the measuring.
    private let ruler = NSTextContainer(), rulerLayout = NSLayoutManager(), rulerText = NSTextStorage()
    func height(_ width: CGFloat) -> CGFloat {
        if let known = heights[width] { return known }
        if rulerLayout.textContainers.isEmpty {
            ruler.lineFragmentPadding = 0
            rulerText.addLayoutManager(rulerLayout)
            rulerLayout.addTextContainer(ruler)
        }
        if rulerText.length == 0, let text = textStorage { rulerText.setAttributedString(text) }
        if ruler.size.width != width { ruler.size = NSSize(width:width,height:.greatestFiniteMagnitude) }
        rulerLayout.ensureLayout(for:ruler)
        let result = ceil(rulerLayout.usedRect(for:ruler).height)
        heights[width] = result
        return result
    }
    /// Swaps everything after `start` for new text, so what is already laid out stays as it is.
    func show(_ text: NSAttributedString,from start: Int) {
        heights = [:]
        guard let storage = textStorage else { return }
        storage.replaceCharacters(in:NSRange(location:start,length:storage.length-start),with:text)
        if rulerText.length > 0, start <= rulerText.length {
            rulerText.replaceCharacters(in:NSRange(location:start,length:rulerText.length-start),with:text)
        }
    }
    private func fit() {
        guard wraps, bounds.width > 0, textContainer?.size.width != bounds.width else { return }
        textContainer?.size = NSSize(width:bounds.width,height:.greatestFiniteMagnitude)
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location:0,length:0))
        return super.resignFirstResponder()
    }
}
private func readingView(wraps: Bool) -> ReadingView {
    let storage = NSTextStorage(), manager = NSLayoutManager()
    let container = NSTextContainer(size:NSSize(width:wraps ? 600 : CGFloat.greatestFiniteMagnitude,height:.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    storage.addLayoutManager(manager)
    manager.addTextContainer(container)
    let view = ReadingView(frame:.zero,textContainer:container)
    view.wraps = wraps
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.isVerticallyResizable = false
    view.isHorizontallyResizable = false
    view.linkTextAttributes = [.foregroundColor:NSColor(Ink.accent),.underlineStyle:NSUnderlineStyle.single.rawValue,.cursor:NSCursor.pointingHand]
    view.selectedTextAttributes = [.backgroundColor:NSColor.selectedTextBackgroundColor]
    return view
}
private func measure(_ view: NSTextView) -> NSSize {
    guard let manager = view.layoutManager, let container = view.textContainer else { return .zero }
    manager.ensureLayout(for:container)
    let used = manager.usedRect(for:container)
    return NSSize(width:ceil(used.width),height:ceil(used.height))
}

/// A run of headings, paragraphs and lists in one text view, so a selection can cross all of them.
struct ProseText: NSViewRepresentable {
    let items: [Prose]
    var size: CGFloat = 15
    var color = NSColor.labelColor
    final class Coordinator { var items: [Prose] = [], lengths: [Int] = [] }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSTextView { readingView(wraps:true) }
    func updateNSView(_ text: NSTextView,context: Context) {
        guard let view = text as? ReadingView else { return }
        let old = context.coordinator
        guard old.items != items else { return }
        var same = 0
        while same < min(old.items.count,items.count), old.items[same] == items[same] { same += 1 }
        // The item before the first change may be spaced differently now that something else follows it.
        let start = max(0,same-1)
        let pieces = Markdown.attributed(items,from:start,size:size,color:color)
        let text = NSMutableAttributedString()
        pieces.forEach { text.append($0) }
        let kept = view.selectedRange()
        view.show(text,from:old.lengths.prefix(start).reduce(0,+))
        old.items = items
        old.lengths = old.lengths.prefix(start) + pieces.map(\.length)
        if kept.length > 0, NSMaxRange(kept) <= view.textStorage?.length ?? 0 { view.setSelectedRange(kept) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize,nsView view: NSTextView,context: Context) -> CGSize? {
        let offered = proposal.width ?? 720
        let width = offered.isFinite ? max(offered,40) : 720
        return CGSize(width:width,height:(view as? ReadingView)?.height(width) ?? 0)
    }
}

/// Scrolls sideways itself and hands vertical scrolling to the conversation.
private final class SidewaysScroll: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with:event) }
        else { super.scrollWheel(with:event) }
    }
}
private struct CodeText: NSViewRepresentable {
    let text, language: String
    final class Coordinator { var text: String?; var size = NSSize.zero }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SidewaysScroll()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.documentView = readingView(wraps:false)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView,context: Context) {
        guard context.coordinator.text != text, let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.text = text
        view.textStorage?.setAttributedString(Markdown.code(text,language:language,size:13))
        context.coordinator.size = measure(view)
        view.setFrameSize(context.coordinator.size)
    }
    func sizeThatFits(_ proposal: ProposedViewSize,nsView scroll: NSScrollView,context: Context) -> CGSize? {
        let size = context.coordinator.size
        return CGSize(width:proposal.width.map { $0.isFinite ? $0 : size.width } ?? size.width,height:max(size.height,16))
    }
}

struct CopyButton: View {
    let text: String
    var label: String? = nil
    var help = "Copy"
    @Stored private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text,forType:.string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { copied = false }
        } label: {
            HStack(spacing:4) {
                Image(systemName:copied ? "checkmark" : "doc.on.doc").frame(width:14)
                if let label { Text(copied ? "Copied" : label) }
            }.contentShape(Rectangle())
        }.buttonStyle(QuietButton()).help(help).accessibilityLabel(copied ? "Copied" : help)
    }
}

/// Small secondary controls: quiet until the pointer or keyboard reaches them.
struct QuietButton: ButtonStyle {
    @Stored private var over = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:12)).foregroundStyle(over && enabled ? Color.primary : Color.secondary)
            .padding(.horizontal,6).padding(.vertical,4)
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : over && enabled ? 0.07 : 0),in:RoundedRectangle(cornerRadius:6))
            .opacity(enabled ? 1 : 0.4).onHover { over = $0 }
    }
}

private struct CodeBlock: View, Equatable {
    let language, text: String
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text(language.isEmpty ? "Code" : language).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text:text,label:"Copy",help:"Copy code")
            }.padding(.leading,14).padding(.trailing,8).padding(.top,6).padding(.bottom,2)
            CodeText(text:text,language:language).padding(.horizontal,14).padding(.bottom,13).padding(.top,4)
        }
        .background(Ink.code,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Ink.hairline,lineWidth:1))
    }
}

private struct TableBlock: View, Equatable {
    let header: [String], alignment: [Int], rows: [[String]]
    private func cell(_ text: String,_ column: Int,bold: Bool) -> some View {
        let edge: HorizontalAlignment = alignment[column] == 0 ? .center : alignment[column] == 1 ? .trailing : .leading
        return Text(AttributedString(Markdown.inline(text,size:14,weight:bold ? .semibold : .regular)))
            .textSelection(.enabled).lineSpacing(3).multilineTextAlignment(edge == .center ? .center : edge == .trailing ? .trailing : .leading)
            .fixedSize(horizontal:false,vertical:true).padding(.vertical,8).padding(.trailing,18).gridColumnAlignment(edge)
    }
    var body: some View {
        Grid(alignment:.topLeading,horizontalSpacing:0,verticalSpacing:0) {
            GridRow { ForEach(header.indices,id:\.self) { cell(header[$0],$0,bold:true) } }
            ForEach(rows.indices,id:\.self) { r in
                Rectangle().fill(Ink.hairline).frame(height:1).gridCellUnsizedAxes(.horizontal)
                GridRow { ForEach(header.indices,id:\.self) { cell(rows[r][$0],$0,bold:false) } }
            }
        }
    }
}

/// Remembers how far a growing reply has been parsed.
private final class Reader {
    private var text = "", place = Markdown.Place()
    func blocks(_ new: String) -> [Block] {
        if !new.utf8.starts(with:text.utf8) { place = Markdown.Place() }
        text = new
        return Markdown.parse(new,from:&place)
    }
}

struct MarkdownView: View, Equatable {
    let text: String
    @Stored private var reader = Reader()
    static func == (a: MarkdownView,b: MarkdownView) -> Bool { a.text == b.text }
    var body: some View {
        let blocks = reader.blocks(text)
        VStack(alignment:.leading,spacing:14) {
            ForEach(blocks.indices,id:\.self) { i in
                switch blocks[i] {
                case .prose(let items): ProseText(items:items)
                case .code(let language,let code): CodeBlock(language:language,text:code).equatable()
                case .table(let header,let alignment,let rows): TableBlock(header:header,alignment:alignment,rows:rows).equatable()
                case .rule: Rectangle().fill(Ink.hairline).frame(height:1).padding(.vertical,4)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
