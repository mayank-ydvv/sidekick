import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The README demo GIF: the real notch, chat and command card, drawn offscreen with sample data and put on a plain
/// "desktop". Not a screen recording, so nothing on the Mac's screen is captured.
///   CFFIXED_USER_HOME=/tmp/sidekick-demo Sidekick -readmeGif <folder>   → <folder>/demo.gif (+ frames/ for checking)
@MainActor
extension ReadmeShots {
    private static let canvas = CGSize(width: 960, height: 640)
    /// Panels are drawn at 90 % so the big chat panel fits.
    private static let scale: CGFloat = 0.9
    private static let menuBar: CGFloat = 32 * 0.9
    private static let desktop = NSColor(red: 0.105, green: 0.11, blue: 0.15, alpha: 1)
    private static let bar = NSColor(red: 0.16, green: 0.165, blue: 0.21, alpha: 1)

    private struct Frame { var image: CGImage; var delay: Double }

    private enum Layer {
        case notch(CGImage)                 // hangs from the top edge
        case card(CGImage)                  // just under the menu bar
        case document(selected: Bool)       // a text window in the middle
    }

    static func runGif(env: AppEnvironment, folder: String) async {
        let realHome = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? ""
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, NSHomeDirectory() != realHome else {
            print("README refusing: run with CFFIXED_USER_HOME pointing at an empty folder"); fflush(stdout); exit(1)
        }
        DemoMode.active = true
        WindowManager.offscreen = true
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("frames"), withIntermediateDirectories: true)
        env.state.hasAPIKey = true
        await seed(env, answerSwiftQuestion: false)

        let notch = NotchController { c in AnyView(ChatView(ctx: env.chatContext(c))) }
        notch.ui.island = env.island
        notch.ui.hubServices = env.hub
        notch.settings = env.settings
        notch.openSettings = { _ in }
        var frames: [Frame] = []
        func shoot(_ layers: [Layer], caption: String, quote: String? = nil, delay: Double) {
            frames.append(Frame(image: compose(layers, caption: caption, quote: quote), delay: delay))
        }
        func panel() -> CGImage? { grab(notch.panel.contentView) }
        await settle(0.6)

        // 1. Voice: hold ⌃⌥, the words appear as you speak, then thinking and speaking in the notch.
        let question = "how do i unwrap an optional in swift?".split(separator: " ").map(String.init)
        if let p = panel() { shoot([.notch(p)], caption: "hold ⌃⌥ and just ask", delay: 0.9) }
        notch.setActivity(.listening)
        for i in 0..<16 {
            notch.ui.activityLevel = Float(0.35 + 0.3 * sin(Double(i) * 1.7) + 0.15 * sin(Double(i) * 0.6))
            await settle(0.06)
            let words = question.prefix(min(question.count, (i * question.count) / 12 + 1)).joined(separator: " ")
            if let p = panel() { shoot([.notch(p)], caption: "hold ⌃⌥ and just ask", quote: words, delay: 0.09) }
        }
        let quote = question.joined(separator: " ")
        notch.setActivity(.thinking)
        for _ in 0..<8 { await settle(0.08); if let p = panel() { shoot([.notch(p)], caption: "thinking…", quote: quote, delay: 0.09) } }
        notch.setActivity(.speaking)
        for i in 0..<14 {
            notch.ui.activityLevel = Float(0.4 + 0.35 * sin(Double(i) * 1.3))
            await settle(0.07)
            if let p = panel() { shoot([.notch(p)], caption: "it answers out loud", quote: quote, delay: 0.09) }
        }
        notch.setActivity(.none)
        await settle(0.4)

        // 2. Hover: the notch opens to music, weather, a timer and the calendar.
        notch.select(.home)
        notch.open(.peek)
        for _ in 0..<7 { await settle(0.035); if let p = panel() { shoot([.notch(p)], caption: "hover the notch for music, weather and your day", delay: 0.05) } }
        await settle(1.0)
        if let p = panel() { shoot([.notch(p)], caption: "hover the notch for music, weather and your day", delay: 2.2) }
        notch.close()
        await settle(0.5)

        // 3. Chat: type a question, the answer streams in.
        notch.select(.chat)
        notch.open(.compact)
        await settle(0.8)
        if let c = env.chat.visibleConversations.first(where: { $0.title.hasPrefix("explain") }) { env.chat.selectedId = c.id }
        await settle(1.2)
        if let p = panel() { shoot([.notch(p)], caption: "or type, right in the notch", delay: 1.0) }
        let streaming = StreamingMessage()
        env.chat.streaming = streaming
        for chunk in chunks(swiftAnswer, words: 4) {
            streaming.append(chunk)
            await settle(0.05)
            if let p = panel() { shoot([.notch(p)], caption: "answers stream in, with code you can copy", delay: 0.07) }
        }
        await settle(0.4)
        if let p = panel() { shoot([.notch(p)], caption: "answers stream in, with code you can copy", delay: 2.4) }
        env.chat.streaming = nil
        notch.close()
        await settle(0.5)

        // 4. AI command: select text anywhere, press a key, get a summary.
        shoot([.document(selected: false)], caption: "select text in any app…", delay: 1.0)
        shoot([.document(selected: true)], caption: "…and press ⌃⇧⌘U", delay: 0.9)
        let summarize = AICommand.defaults.first { $0.id == "summarize" }!
        let bullets = [
            "- **Sidekick lives in your Mac's notch** and answers out loud when you hold a key and ask.",
            "- **It sees your screen** to explain, point at buttons and take notes from calls.",
            "- **It can act for you:** open apps, fill forms, rewrite text and run small tasks.",
        ]
        for n in 1...bullets.count {
            env.commands.showDemo(summarize, input: "", output: bullets.prefix(n).joined(separator: "\n"))
            await settle(0.5)
            if let c = grab(env.commandCard.view) {
                shoot([.document(selected: true), .card(c)], caption: "summarize, fix grammar, shorten or translate with one key",
                      delay: n == bullets.count ? 3.0 : 0.4)
            }
        }
        env.commands.close()

        write(frames, to: dir)
        exit(0)
    }

    /// Splits text into pieces of about `words` words, keeping spaces and line breaks.
    private static func chunks(_ text: String, words: Int) -> [String] {
        var out: [String] = [], cur = "", count = 0
        for ch in text {
            cur.append(ch)
            if ch == " " || ch == "\n" {
                count += 1
                if count >= words { out.append(cur); cur = ""; count = 0 }
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func grab(_ view: NSView?) -> CGImage? {
        guard let view, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    // MARK: Drawing

    private static func compose(_ layers: [Layer], caption: String, quote: String?) -> CGImage {
        let w = canvas.width, h = canvas.height
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        desktop.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        bar.setFill(); NSRect(x: 0, y: h - menuBar, width: w, height: menuBar).fill()

        for layer in layers {
            switch layer {
            case .document(let selected): drawDocument(selected: selected)
            case .notch(let img), .card(let img):
                // Captures are 2x pixels.
                let size = CGSize(width: CGFloat(img.width) / 2 * scale, height: CGFloat(img.height) / 2 * scale)
                var top = h
                if case .card = layer { top = h - menuBar - 4 }
                NSImage(cgImage: img, size: size).draw(in: NSRect(x: (w - size.width) / 2, y: top - size.height, width: size.width, height: size.height))
            }
        }

        if let quote {
            let s = NSAttributedString(string: "“\(quote)”", attributes: [
                .font: rounded(26, .medium), .foregroundColor: NSColor(white: 1, alpha: 0.92),
            ])
            let sz = s.size()
            s.draw(at: NSPoint(x: (w - sz.width) / 2, y: h * 0.48))
        }
        let c = NSAttributedString(string: caption, attributes: [.font: rounded(22, .semibold), .foregroundColor: NSColor.white])
        let cs = c.size()
        let pill = NSRect(x: (w - cs.width) / 2 - 18, y: 26, width: cs.width + 36, height: cs.height + 16)
        NSColor(white: 1, alpha: 0.08).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        c.draw(at: NSPoint(x: (w - cs.width) / 2, y: 34))

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private static func drawDocument(selected: Bool) {
        let win = NSRect(x: (canvas.width - 620) / 2, y: 100, width: 620, height: 290)
        NSColor(white: 0, alpha: 0.35).setFill()
        NSBezierPath(roundedRect: win.offsetBy(dx: 0, dy: -6), xRadius: 12, yRadius: 12).fill()
        NSColor(white: 0.97, alpha: 1).setFill()
        NSBezierPath(roundedRect: win, xRadius: 12, yRadius: 12).fill()
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: win.minX + 16 + CGFloat(i) * 20, y: win.maxY - 24, width: 12, height: 12)).fill()
        }
        let title = NSAttributedString(string: "product notes", attributes: [.font: rounded(20, .bold), .foregroundColor: NSColor(white: 0.12, alpha: 1)])
        title.draw(at: NSPoint(x: win.minX + 36, y: win.maxY - 72))
        let body = """
        Sidekick is an AI buddy that lives in your Mac's notch. Hold a key and ask out loud: it looks at your screen, \
        answers in a natural voice and points at exactly where to click. It can also do small tasks for you, like \
        opening apps, filling in forms or rewriting what you selected.
        """
        let para = NSMutableParagraphStyle(); para.lineSpacing = 4
        let text = NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: 16), .paragraphStyle: para,
                                                                .foregroundColor: NSColor(white: 0.2, alpha: 1)])
        let box = NSRect(x: win.minX + 36, y: win.minY + 30, width: win.width - 72, height: win.height - 120)
        let used = text.boundingRect(with: box.size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        if selected {
            NSColor.systemBlue.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: NSRect(x: box.minX - 4, y: box.maxY - used.height - 3, width: used.width + 8, height: used.height + 6),
                         xRadius: 4, yRadius: 4).fill()
        }
        // (A little taller than measured, or the last line's descenders get clipped.)
        text.draw(with: NSRect(x: box.minX, y: box.maxY - used.height - 6, width: box.width, height: used.height + 6),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    // MARK: GIF

    private static func write(_ frames: [Frame], to dir: URL) {
        let url = dir.appendingPathComponent("demo.gif")
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (i, f) in frames.enumerated() {
            CGImageDestinationAddImage(dst, f.image, [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: f.delay, kCGImagePropertyGIFUnclampedDelayTime: f.delay,
            ]] as CFDictionary)
            // A few frames as PNGs, to check by eye.
            if i % 8 == 0 || f.delay >= 0.9 {
                let rep = NSBitmapImageRep(cgImage: f.image)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(String(format: "frames/%03d.png", i)))
            }
        }
        CGImageDestinationFinalize(dst)
        let total = frames.reduce(0) { $0 + $1.delay }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        print(String(format: "README gif %d frames, %.1f s, %.1f MB", frames.count, total, Double(bytes) / 1_048_576))
        fflush(stdout)
    }
}
