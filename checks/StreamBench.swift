import AppKit
import SwiftUI

/// Times the reply view as a long answer streams in, in a hidden window. Built by checks/bench_stream.sh.
@main struct StreamBench {
    @MainActor static func main() {
        _ = NSApplication.shared
        let section = "## Section\nSome **bold** text with `code` and a [link](https://example.com) that runs on for a while so that it wraps over more than one line in the window, as replies do.\n\n- first point with *emphasis*\n- second point\n  - nested point\n\n```swift\nfunc add(_ a: Int, _ b: Int) -> Int {\n    return a + b // sum\n}\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n"
        let prose = "A paragraph with **bold** words, some `code`, and enough text to wrap over a few lines in the reply column, the way a long story or explanation usually does when a model writes it.\n\n"
        for (name,unit) in [("mixed",section),("prose",prose)] {
            let full = String(repeating:unit,count:24_000/unit.count)
            let host = NSHostingView(rootView:AnyView(EmptyView()))
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:800),styleMask:[.titled],backing:.buffered,defer:false)
            window.contentView = host
            let step = 60
            var times: [Double] = [], end = full.startIndex
            while end < full.endIndex {
                end = full.index(end,offsetBy:step,limitedBy:full.endIndex) ?? full.endIndex
                let text = String(full[..<end]), began = CFAbsoluteTimeGetCurrent()
                autoreleasepool {
                    host.rootView = AnyView(MarkdownView(text:text).frame(width:700))
                    host.layoutSubtreeIfNeeded()
                    _ = host.fittingSize
                }
                times.append((CFAbsoluteTimeGetCurrent()-began)*1000)
            }
            if CommandLine.arguments.count > 1 {
                // The streamed view, then one drawn from scratch, for comparing builds.
                for (kind,view) in [("streamed",host),("fresh",NSHostingView(rootView:AnyView(MarkdownView(text:full).frame(width:700))))] {
                    window.contentView = view
                    view.frame = NSRect(origin:.zero,size:view.fittingSize)
                    view.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until:Date()+0.3)
                    let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                    view.cacheDisplay(in:view.bounds,to:rep)
                    try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1] + "-\(name)-\(kind).png"))
                }
            }
            let late = times.suffix(times.count/10).sorted(), all = times.reduce(0,+)
            print("\(name): \(full.count) characters, \(times.count) updates, \(Int(all)) ms in all, last tenth median \(String(format:"%.1f",late[late.count/2])) ms, worst \(String(format:"%.1f",times.max()!)) ms")
        }
    }
}
