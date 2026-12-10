import AppKit
import SwiftUI

/// The small card under the notch that shows an AI command's answer. It never takes focus from the app you're in,
/// so "paste over selection" lands back where you were. Esc closes it.
@MainActor
final class CommandCardController {
    private let panel: NSPanel
    static let size = CGSize(width: 440, height: 360)

    init(runner: AICommandRunner) {
        panel = KeyablePanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: CommandCardView(runner: runner))
    }

    func show() {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) - 6
        let x = WindowManager.offscreen ? -20000 : screen.frame.midX - Self.size.width / 2
        panel.setFrameOrigin(CGPoint(x: x, y: top - Self.size.height))
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }

    /// For UI snapshots.
    var view: NSView? { panel.contentView }
}

struct CommandCardView: View {
    let runner: AICommandRunner

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            header
            content
            if let note = runner.note {
                Label(note, systemImage: "info.circle").font(.ui(.caption)).foregroundStyle(Theme.dimText)
            }
            if runner.phase == .done { actions }
        }
        .padding(Theme.Space.l)
        .frame(width: CommandCardController.size.width - 16, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Palette.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "sparkles").foregroundStyle(Theme.info)
            Text(runner.command?.name.lowercased() ?? "ai command").font(.ui(.title, weight: .semibold))
            if runner.source != .selection {
                Text(runner.source == .clipboard ? "clipboard" : "selection")
                    .font(.ui(.caption)).foregroundStyle(Theme.dimText)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Palette.field))
            }
            Spacer()
            Button { runner.close() } label: { Image(systemName: "xmark").font(.ui(.small, weight: .semibold)) }
                .buttonStyle(.borderless).foregroundStyle(Theme.dimText)
                .help("close (esc)").accessibilityLabel("close")
        }
    }

    @ViewBuilder private var content: some View {
        switch runner.phase {
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").font(.ui(.body)).foregroundStyle(Theme.warning)
        case .working where runner.output.isEmpty:
            HStack(spacing: Theme.Space.s) {
                ProgressView().controlSize(.small)
                Text("thinking…").font(.ui(.body)).foregroundStyle(Theme.dimText)
            }
        default:
            ScrollView {
                MarkdownView(blocks: Markdown.parse(runner.output))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        HStack(spacing: Theme.Space.s) {
            pill("copy", "doc.on.doc") { runner.copyOutput() }
            pill(runner.command?.output == .replace ? "replace selection" : "paste", "arrow.down.doc") { runner.pasteOutput() }
            pill("ask more in chat", "bubble.left") { runner.askInChat() }
            Spacer()
        }
    }

    private func pill(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.ui(.small, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Palette.field))
        }
        .buttonStyle(.plain)
    }
}
