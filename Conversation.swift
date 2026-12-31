import AppKit
import SwiftUI

struct Conversation: View {
    @ObservedObject var lib: Library
    var body: some View {
        Group {
            if let chat = lib.chat, !chat.turns.isEmpty {
                VStack(spacing:0) {
                    ThreadView(lib:lib,chat:chat,ready:lib.model.installed).id(chat.id)
                    Composer(lib:lib).padding(.bottom,18)
                }
            } else {
                VStack(spacing:26) {
                    Text("What’s on your mind?").font(.system(size:31,weight:.medium,design:.serif))
                    Composer(lib:lib)
                    Text(summary).font(.system(size:12)).foregroundStyle(.secondary)
                }.padding(.bottom,60).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.background(Ink.canvas)
    }
    private var summary: String {
        let m = lib.model
        guard m.installed else { return "Choose a model to start." }
        return "\(m.title) runs on this Mac with \(m.engine). \(m.size) on disk, \(lib.options.context.formatted()) token context."
    }
}

private struct Position: Equatable { var offset, gap, content: CGFloat; var window: CGSize }
private final class Moment { var date = Date.distantPast }

struct ThreadView: View {
    let lib: Library
    let chat: Chat
    let ready: Bool
    @Stored private var follow = true
    @Stored private var resized = Moment()
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment:.leading,spacing:26) {
                    ForEach(chat.turns) { turn in
                        let last = turn.id == chat.turns.last?.id
                        if turn.user { Question(text:turn.content).equatable() }
                        else if last && lib.running == chat.id { LiveAnswer(lib:lib,reply:lib.reply) }
                        else {
                            Answer(turn:turn,last:last,canRetry:last && lib.running == nil && ready) { lib.retry() }.equatable()
                        }
                    }
                    Color.clear.frame(height:1).id("bottom")
                }.frame(maxWidth:740).padding(.horizontal,32).padding(.top,28).padding(.bottom,12).frame(maxWidth:.infinity)
            }
            // New text and resizing also move the end away, so only scrolling up lets go of it.
            .onScrollGeometryChange(for:Position.self) { g in
                Position(offset:g.contentOffset.y,gap:g.contentSize.height-g.contentOffset.y-g.containerSize.height-g.contentInsets.top,
                         content:g.contentSize.height,window:g.containerSize)
            } action: { old,new in
                if new.window != old.window { resized.date = Date() }
                let settling = Date().timeIntervalSince(resized.date) < 0.3
                if new.gap < 60 { follow = true }
                else if new.content != old.content || settling { if follow { proxy.scrollTo("bottom",anchor:.bottom) } }
                else if new.offset < old.offset-1 { follow = false }
            }
            .onAppear { proxy.scrollTo("bottom",anchor:.bottom) }
            .onChange(of:chat.turns.count) { _,_ in follow = true; proxy.scrollTo("bottom",anchor:.bottom) }
            .onChange(of:lib.running) { _,_ in if follow { proxy.scrollTo("bottom",anchor:.bottom) } }
            .background { if lib.running == chat.id { Follower(reply:lib.reply) { if follow { proxy.scrollTo("bottom",anchor:.bottom) } } } }
            .overlay(alignment:.bottom) {
                if !follow {
                    Button { withAnimation(.easeOut(duration:0.2)) { proxy.scrollTo("bottom",anchor:.bottom) } } label: {
                        Image(systemName:"arrow.down").font(.system(size:13,weight:.semibold)).frame(width:32,height:32)
                            .background(Ink.field,in:Circle()).overlay(Circle().strokeBorder(Ink.hairline))
                            .shadow(color:.black.opacity(0.12),radius:6,y:2)
                    }.buttonStyle(.plain).padding(.bottom,10).help("Jump to the latest message").accessibilityLabel("Jump to the latest message")
                }
            }
        }
    }
}

/// Watches the reply on its own so scrolling along doesn't redraw the thread.
private struct Follower: View {
    @ObservedObject var reply: Reply
    let move: () -> Void
    var body: some View { Color.clear.onChange(of:reply.revision) { _,_ in move() } }
}

private struct Question: View, Equatable {
    let text: String
    var body: some View {
        Text(verbatim:text).textSelection(.enabled).font(.system(size:15)).lineSpacing(4)
            .padding(.vertical,10).padding(.horizontal,16)
            .background(Ink.bubble,in:RoundedRectangle(cornerRadius:18))
            .frame(maxWidth:560,alignment:.trailing).frame(maxWidth:.infinity,alignment:.trailing)
            // No custom accessibility label here: on selectable text it recurses until the app crashes.
    }
}

private struct Answer: View, Equatable {
    let turn: Turn
    let last, canRetry: Bool
    let retry: () -> Void
    @Stored private var over = false
    static func == (a: Answer,b: Answer) -> Bool { a.turn == b.turn && a.last == b.last && a.canRetry == b.canRetry }

    private var numbers: String {
        guard let s = turn.stats else { return "" }
        var parts: [String] = []
        if let tps = s.tps { parts.append(tps < 10 ? String(format:"%.1f tok/s",tps) : "\(Int(tps.rounded())) tok/s") }
        if let n = s.output { parts.append("\(n.formatted()) tokens") }
        if let t = s.seconds { parts.append(String(format:"%.1f s",t)) }
        return parts.joined(separator:" · ")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if let thoughts = turn.thoughts { Thinking(text:thoughts,seconds:turn.thoughtSeconds,live:false) }
            if !turn.content.isEmpty { MarkdownView(text:turn.content).equatable() }
            if let note = turn.note {
                Label(note,systemImage:turn.outcome == "failed" ? "exclamationmark.triangle" : "info.circle")
                    .font(.system(size:13)).foregroundStyle(turn.outcome == "failed" ? Ink.warning : Color.secondary)
                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:2) {
                if !turn.content.isEmpty { CopyButton(text:turn.content,help:"Copy reply") }
                if canRetry {
                    Button(action:retry) { Image(systemName:"arrow.clockwise").frame(width:14) }
                        .buttonStyle(QuietButton()).help("Answer again").accessibilityLabel("Answer again")
                }
                if turn.partial && turn.outcome != "failed" { Text(turn.outcome == "stopped" ? "Stopped" : "Interrupted").padding(.leading,6) }
                Text(numbers).monospacedDigit().padding(.leading,6)
                    .help(turn.stats?.first.map { String(format:"First word after %.1f s",$0) } ?? "")
                Spacer(minLength:0)
            }
            .font(.system(size:12)).foregroundStyle(.secondary).padding(.leading,-6)
            .opacity(last || over || turn.partial ? 1 : 0)
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()).onHover { over = $0 }
    }
}

private struct LiveAnswer: View {
    let lib: Library
    @ObservedObject var reply: Reply
    private var status: String {
        switch lib.phase {
        case .loading: return "Loading \(lib.loaded?.title ?? "the model")…"
        case .stopping: return "Making room in memory…"
        case .halting: return "Stopping…"
        default:
            if let p = reply.prefill { return "Reading the conversation, \(Int(p*100))%" }
            return reply.thoughts.isEmpty ? "Starting…" : ""
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !reply.thoughts.isEmpty { Thinking(text:reply.thoughts,seconds:reply.thoughtSeconds,live:reply.text.isEmpty) }
            if !reply.text.isEmpty { MarkdownView(text:reply.text).equatable() }
            HStack(spacing:7) {
                if reply.text.isEmpty && !status.isEmpty { ProgressView().controlSize(.small); Text(status) }
                else if reply.tokens > 0 {
                    Text(reply.tps.map { "\(Int($0.rounded())) tok/s · \(reply.tokens.formatted()) tokens" } ?? "\(reply.tokens) tokens").monospacedDigit()
                }
            }.font(.system(size:12)).foregroundStyle(.secondary).frame(height:22)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct Thinking: View {
    let text: String
    let seconds: Double?
    let live: Bool
    @Stored private var open = false
    private var title: String {
        if live { return "Thinking…" }
        guard let seconds else { return "Thought it through" }
        return seconds < 1 ? "Thought for a moment" : "Thought for \(Int(seconds.rounded())) s"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Button { open.toggle() } label: {
                HStack(spacing:6) {
                    if live { ProgressView().controlSize(.mini) }
                    Text(title)
                    Image(systemName:"chevron.right").font(.system(size:9,weight:.bold)).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(QuietButton()).padding(.leading,-6).help(open ? "Hide the model’s thinking" : "Show the model’s thinking")
            if open {
                ProseText(items:text.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\n\n").map { Prose(kind:.paragraph,text:$0) },
                          size:13,color:.secondaryLabelColor).padding(.leading,16)
            }
        }
    }
}

// MARK: Composer

struct Composer: View {
    @ObservedObject var lib: Library
    @FocusState private var editing: Bool

    private var elsewhere: String? {
        guard lib.running != nil, !lib.replying else { return nil }
        return "\(lib.loaded?.title ?? "A model") is replying in another chat. You can send when it’s done."
    }
    private var used: Int? { lib.chat?.turns.last { $0.stats?.used != nil }?.stats?.used }
    var body: some View {
        VStack(spacing:8) {
            if let issue = lib.issue {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Image(systemName:"exclamationmark.triangle").foregroundStyle(Ink.warning)
                    Text(issue).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button { lib.issue = nil } label: { Image(systemName:"xmark") }.buttonStyle(QuietButton()).accessibilityLabel("Dismiss")
                }.font(.system(size:13)).padding(.horizontal,6)
            }
            if let elsewhere { Text(elsewhere).font(.system(size:12)).foregroundStyle(.secondary) }
            VStack(alignment:.leading,spacing:8) {
                TextField(lib.model.installed ? "Message \(lib.model.title)" : "This chat’s model was removed from the list",text:$lib.draft,axis:.vertical)
                    .lineLimit(1...10).textFieldStyle(.plain).font(.system(size:15)).focused($editing).disabled(!lib.model.installed)
                    .onKeyPress(keys:[.return]) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        lib.send()
                        return .handled
                    }.padding(.horizontal,6).padding(.top,4)
                HStack(spacing:6) {
                    if lib.model.canToggleThinking { ThinkToggle(on:lib.options.thinking) { lib.setThinking(!lib.options.thinking) } }
                    Button { lib.sheet = .settings } label: { Image(systemName:"slider.horizontal.3").font(.system(size:14)) }
                        .buttonStyle(QuietButton()).help("Model settings  ⌘,").accessibilityLabel("Model settings").disabled(!lib.model.installed || lib.replying)
                    Spacer(minLength:0)
                    if let used { ContextMeter(used:used,limit:lib.options.context) }
                    if lib.replying {
                        Button { lib.stop() } label: { RoundIcon(symbol:"stop.fill",on:true) }
                            .buttonStyle(.plain).disabled(lib.phase == .halting).help("Stop  ⎋").accessibilityLabel("Stop")
                    } else {
                        Button { lib.send() } label: { RoundIcon(symbol:"arrow.up",on:lib.canSend) }
                            .buttonStyle(.plain).disabled(!lib.canSend).help("Send  ↩").accessibilityLabel("Send")
                    }
                }
            }
            .padding(10)
            .background(Ink.field,in:RoundedRectangle(cornerRadius:22))
            .overlay(RoundedRectangle(cornerRadius:22).strokeBorder(editing ? Color.primary.opacity(0.28) : Ink.hairline,lineWidth:1))
            .shadow(color:.black.opacity(0.07),radius:10,y:3)
            .contentShape(Rectangle()).onTapGesture { editing = true }
        }
        .frame(maxWidth:760).padding(.horizontal,22)
        .onAppear { editing = true }.onChange(of:lib.focus) { _,_ in editing = true }
    }
}

private struct RoundIcon: View {
    let symbol: String
    let on: Bool
    var body: some View {
        Image(systemName:symbol).font(.system(size:14,weight:.bold)).foregroundStyle(on ? Ink.onAccent : Color.secondary)
            .frame(width:32,height:32).background(on ? Ink.accent : Color.primary.opacity(0.09),in:Circle()).contentShape(Circle())
    }
}

private struct ThinkToggle: View {
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            HStack(spacing:5) {
                Image(systemName:"brain").font(.system(size:12))
                Text("Think").font(.system(size:13,weight:.medium))
            }
            .foregroundStyle(on ? Ink.accent : Color.secondary).padding(.horizontal,11).frame(height:30)
            .background(on ? Ink.accent.opacity(0.13) : .clear,in:Capsule())
            .overlay(Capsule().strokeBorder(on ? Color.clear : Ink.hairline)).contentShape(Capsule())
        }
        .buttonStyle(.plain).help(on ? "Thinking is on. Replies take longer." : "Let the model think before it answers")
        .accessibilityLabel("Think before answering").accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

private struct ContextMeter: View {
    let used, limit: Int
    var body: some View {
        let share = Double(used)/Double(max(limit,1))
        Text(share < 0.01 ? "<1% of context" : "\(Int((share*100).rounded()))% of context")
            .font(.system(size:12)).monospacedDigit().foregroundStyle(share > 0.85 ? Ink.warning : Color.secondary).padding(.trailing,6)
            .help("This chat fills \(used.formatted()) of \(limit.formatted()) tokens")
    }
}
