import AppKit
import DropyCore

/// Presentation only. Capture, docking and selected-window identity remain owned by
/// their coordinators; every size uses the same renderer instance.
@MainActor
final class OverlayWorkspaceView: NSView {
    let apps = NSPopUpButton(frame: .zero, pullsDown: true)
    let expand = NSButton()
    let pin = NSButton()
    var isPinned = false { didSet { updatePin() } }

    private func updatePin() {
        pin.state = isPinned ? .on : .off
        pin.contentTintColor = isPinned ? DropyAppearance.accent : NSColor(white: 0.8, alpha: 1)
        pin.image = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: nil)
        let label = isPinned ? "unpin" : "pin, to keep watching it"
        pin.toolTip = isPinned ? "unpin · use the app again" : "pin · keep a view-only picture of it on every desktop"
        pin.setAccessibilityLabel(label)
    }
    /// A plain field with its own icon: the system's search field draws its icon over the text when it has no border.
    let search = NSTextField()
    private let searchIcon = NSImageView()
    let searchSurface = PickerSearchSurface()
    var searchShowsFocus = false { didSet { updateSearchFocus() } }
    private func updateSearchFocus() {
        searchSurface.layer?.borderColor = NSColor.white.withAlphaComponent(searchShowsFocus ? 0.30 : 0.10).cgColor
    }
    let pickerCount = NSTextField(labelWithString: "")
    let pickerSection = NSTextField(labelWithString: "open windows")
    private let footerDivider = NSView()
    let scroll = NSScrollView()
    let windowList = TopDownStack()
    let previewShell = NSView()
    let status = NSTextField(wrappingLabelWithString: "finding open windows…")
    let pickerHeading = NSTextField(labelWithString: "open in the notch")
    let pickerHint = NSTextField(labelWithString: "↑ ↓  choose     ↵  open     esc  close")
    private let emptyIcon = NSImageView()
    let interaction = NSTextField(wrappingLabelWithString: "")
    let privacy = NSButton(title: "open privacy settings", target: nil, action: nil)
    /// Shows a docked window that cannot come here (another desktop, full screen).
    let elsewhere = NSButton(title: "go to its desktop", target: nil, action: nil)
    /// Covers the real window's place, with its app's icon, while it moves in or out.
    let cover = WindowCover()
    var previewRect = CGRect.zero
    var showsPreview = false { didSet { needsLayout = true } }
    /// The real window is in the overlay: no window list and no live preview.
    var docked = false { didSet { needsLayout = true } }
    /// While docked, whether the cover hides the window's place.
    var coversWindow = true { didSet { needsLayout = true } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        apps.bezelStyle = .inline
        apps.toolTip = "choose a window"
        apps.setAccessibilityLabel("choose a window")
        expand.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "bigger")
        expand.bezelStyle = .inline
        expand.toolTip = "bigger, or back to its own size"
        expand.setAccessibilityLabel("bigger, or back to its own size")
        pin.bezelStyle = .inline
        pin.setButtonType(.toggle)
        updatePin()
        searchSurface.searchField = search
        search.placeholderString = "search apps or windows…"
        search.font = .systemFont(ofSize: 13)
        search.focusRingType = .none
        search.isBezeled = false
        search.isBordered = false
        search.drawsBackground = false
        searchSurface.wantsLayer = true
        searchSurface.layer?.backgroundColor = NSColor(white: 1, alpha: 0.055).cgColor
        searchSurface.layer?.cornerRadius = 10
        searchSurface.layer?.borderWidth = 1
        updateSearchFocus()
        search.usesSingleLineMode = true
        search.cell?.isScrollable = true
        search.textColor = NSColor(white: 0.95, alpha: 1)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        searchIcon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        searchIcon.contentTintColor = NSColor(white: 0.55, alpha: 1)
        searchIcon.setAccessibilityElement(false)
        searchSurface.addSubview(searchIcon)
        search.setAccessibilityLabel("search apps and windows")
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        windowList.orientation = .vertical
        windowList.alignment = .leading
        windowList.spacing = WindowPickerLayout.rowSpacing
        scroll.documentView = windowList
        previewShell.wantsLayer = true
        previewShell.layer?.backgroundColor = NSColor(calibratedWhite: 0.025, alpha: 1).cgColor
        previewShell.layer?.cornerRadius = 12
        status.font = .systemFont(ofSize: 12)
        status.textColor = NSColor(white: 0.65, alpha: 1)
        emptyIcon.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)
        emptyIcon.contentTintColor = NSColor(white: 0.48, alpha: 1)
        emptyIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyIcon.setAccessibilityElement(false)
        pickerHeading.font = .systemFont(ofSize: 20, weight: .semibold)
        pickerCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pickerCount.textColor = NSColor(white: 0.52, alpha: 1)
        pickerCount.alignment = .right
        pickerSection.font = .systemFont(ofSize: 9, weight: .semibold)
        pickerSection.textColor = NSColor(white: 0.46, alpha: 1)
        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.075).cgColor
        pickerHeading.textColor = NSColor(white: 0.95, alpha: 1)
        pickerHint.font = .systemFont(ofSize: 10)
        pickerHint.textColor = NSColor(white: 0.48, alpha: 1)
        pickerHint.setAccessibilityElement(false)
        interaction.font = .systemFont(ofSize: 10)
        interaction.textColor = NSColor(white: 0.78, alpha: 1)
        interaction.maximumNumberOfLines = 2
        interaction.isHidden = true
        interaction.wantsLayer = true
        interaction.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.9).cgColor
        interaction.layer?.cornerRadius = 6
        privacy.isHidden = true
        elsewhere.isHidden = true
        elsewhere.bezelStyle = .rounded
        previewShell.addSubview(cover)
        for view in [apps, expand, pin, searchSurface, search, scroll, previewShell, status, pickerHeading, pickerCount, pickerSection, footerDivider, pickerHint, emptyIcon, interaction, privacy, elsewhere] { addSubview(view) }
    }
    /// Layout must settle before scrolling after a catalog rebuild or search.
    func revealSelectedWindow() {
        layoutSubtreeIfNeeded()
        if let row = windowList.arrangedSubviews.compactMap({ $0 as? WindowChoiceButton }).first(where: \.keyboardSelected) {
            row.scrollToVisible(row.bounds)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func layout() {
        super.layout()
        apps.frame = CGRect(x: WorkspaceLayout.topControlInset, y: bounds.height - 30,
                            width: WorkspaceLayout.appSwitcherWidth, height: 24)
        expand.frame = CGRect(x: bounds.width - 38, y: bounds.height - 30, width: 28, height: 24)
        expand.isHidden = !showsPreview || docked
        pin.frame = CGRect(x: bounds.width - (expand.isHidden ? 38 : 70), y: bounds.height - 30, width: 28, height: 24)
        previewShell.frame = previewRect
        // Explicit viewport ownership avoids AppKit autoresizing accumulating an
        // old size during a detached or hidden shell’s layout transition.
        for child in previewShell.subviews { child.frame = previewShell.bounds }
        previewShell.isHidden = docked ? !coversWindow : !showsPreview
        cover.isHidden = !docked
        let choosing = !showsPreview && !docked
        // Everything starts and ends on the same two lines. A label draws its text 2 points in, so it starts earlier.
        let margin = WindowPickerLayout.margin, inner = max(1, bounds.width - 2 * margin)
        let labelX = margin - 2, labelWidth = inner + 4
        pickerHeading.frame = CGRect(x: labelX, y: bounds.height - 72, width: max(1, labelWidth - 90), height: 26)
        pickerCount.frame = CGRect(x: labelX + labelWidth - 90, y: bounds.height - 67, width: 90, height: 16)
        pickerSection.frame = CGRect(x: labelX, y: bounds.height - 148, width: labelWidth, height: 14)
        footerDivider.frame = CGRect(x: margin, y: 74, width: inner, height: 1)
        // Only for an app that is open: here the list itself does the same.
        apps.isHidden = choosing
        pin.isHidden = choosing
        for view in [pickerHeading, pickerCount, pickerSection, footerDivider] { view.isHidden = !choosing }
        pickerHint.frame = CGRect(x: labelX, y: 16, width: labelWidth, height: 16)
        pickerHint.isHidden = !choosing || !privacy.isHidden
        searchSurface.frame = CGRect(x: margin, y: bounds.height - 120, width: inner, height: 36)
        searchIcon.frame = CGRect(x: 11, y: 9, width: 18, height: 18)
        // A native-height field keeps placeholder, caret and selection aligned.
        let line = ceil(search.intrinsicContentSize.height)
        search.frame = CGRect(x: searchSurface.frame.minX + 34, y: searchSurface.frame.minY + ((36 - line) / 2).rounded(),
                              width: max(1, inner - 46), height: line)
        searchSurface.isHidden = !choosing
        search.isHidden = !choosing
        scroll.frame = CGRect(x: margin, y: WindowPickerLayout.bottom, width: inner,
                              height: max(1, bounds.height - WindowPickerLayout.top - WindowPickerLayout.bottom))
        scroll.isHidden = !choosing
        interaction.frame = CGRect(x: 12, y: previewRect.minY + 8,
                                   width: max(1, bounds.width - 24), height: 36)
        elsewhere.frame = CGRect(x: previewRect.midX - 90, y: previewRect.midY - 62, width: 180, height: 28)
        let emptyPicker = choosing && windowList.arrangedSubviews.isEmpty
        emptyIcon.frame = CGRect(x: bounds.midX - 18, y: scroll.frame.midY + 10, width: 36, height: 36)
        emptyIcon.isHidden = !emptyPicker
        status.alignment = showsPreview || docked || emptyPicker ? .center : .left
        status.font = .systemFont(ofSize: choosing ? 11 : 12)
        if emptyPicker {
            status.frame = CGRect(x: 32, y: scroll.frame.midY - 48, width: max(1, bounds.width - 64), height: 48)
        } else if choosing {
            status.frame = CGRect(x: labelX, y: 38, width: labelWidth, height: 28)
        } else {
            status.frame = CGRect(x: 20, y: previewRect.midY - 26, width: max(1, bounds.width - 40), height: 52)
        }
        privacy.frame = CGRect(x: 20, y: 10, width: 180, height: 28)
        let rowWidth = max(1, scroll.contentSize.width)
        for row in windowList.arrangedSubviews { row.frame.size.width = rowWidth }
        windowList.frame.size = CGSize(width: rowWidth, height: max(1, WindowPickerLayout.rowsHeight(windowList.arrangedSubviews.count)))
    }

    func add(_ row: WindowChoiceButton) {
        row.frame = CGRect(x: 0, y: 0, width: max(1, bounds.width - 2 * WindowPickerLayout.margin), height: WindowPickerLayout.rowHeight)
        windowList.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: windowList.widthAnchor).isActive = true
        row.heightAnchor.constraint(equalToConstant: WindowPickerLayout.rowHeight).isActive = true
    }

    /// The list with made-up windows, for the picture check.
    static func sample(rows: Int, message: String) -> NSView {
        let size = WindowPickerLayout.size(rows: rows, available: CGSize(width: 1470, height: 900))
        let view = OverlayWorkspaceView(frame: CGRect(origin: .zero, size: size))
        let names = [("Notes", "Shopping list"), ("Safari", "Example Domain"), ("Music", "Music"), ("Calendar", "December"),
                     ("Mail", "Inbox"), ("Maps", "A window with a very long title that can't possibly fit on one line of this list"),
                     ("Preview", ""), ("Reminders", "Today")]
        let ids = ["Notes", "Safari", "Music", "iCal", "mail", "Maps", "Preview", "reminders"]
        for i in 0..<min(rows, names.count) {
            let row = WindowChoiceButton(title: "", target: nil, action: nil)
            row.configure(appName: names[i].0, windowTitle: names[i].1,
                          icon: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple." + ids[i]).map { NSWorkspace.shared.icon(forFile: $0.path) })
            row.keyboardSelected = i == 0
            view.add(row)
        }
        view.pickerCount.stringValue = "\(rows) window\(rows == 1 ? "" : "s")"
        view.status.stringValue = message
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.needsLayout = true
        return view
    }
}

/// Fills from the top: AppKit puts a list shorter than its scroll view at the bottom otherwise.
final class TopDownStack: NSStackView {
    override var isFlipped: Bool { true }
}

/// Padding around the native search field remains part of its click target.
@MainActor
final class PickerSearchSurface: NSView {
    weak var searchField: NSTextField?
    override func mouseDown(with event: NSEvent) {
        guard let searchField else { return }
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }
}

/// What stands in for a docked window while it moves in or out: the app's icon on the
/// overlay's dark, or on the way out a picture of the window. Any screen capture, even of
/// one window, tells every app on the Mac that the screen is being recorded, and some video
/// players stop playing when they hear it. So there's no picture while a video plays
/// (`allowsPicture`), and plain black takes its place.
@MainActor
final class WindowCover: NSView {
    private let icon = NSImageView()
    private static let iconSide: CGFloat = 64

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows a picture of the window itself, so nothing changes when it covers the real one.
    func show(picture: CGImage) {
        icon.image = nil
        layer?.contentsGravity = .resize
        layer?.contents = picture
    }

    /// Shows the icon of the app with `processID`, or no icon.
    func show(processID: pid_t?) {
        layer?.contents = nil
        icon.image = processID.flatMap { NSRunningApplication(processIdentifier: $0)?.icon }
    }

    override func layout() {
        super.layout()
        let side = min(Self.iconSide, bounds.width / 2, bounds.height / 2)
        icon.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }
}

/// A catalog refresh must never reinterpret an old row index as another window.
@MainActor
final class WindowChoiceButton: NSButton {
    var identity: WindowIdentity?
    var keyboardSelected = false { didSet { needsDisplay = true } }
    private var hovered = false
    private var hoverArea: NSTrackingArea?
    private var appName = ""
    private var documentName = ""
    private var appIcon: NSImage?

    func configure(appName: String, windowTitle: String, icon: NSImage?) {
        self.appName = appName
        documentName = windowTitle.isEmpty ? "untitled window" : windowTitle
        appIcon = icon
        isBordered = false
        focusRingType = .exterior
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel("\(appName), \(documentName)")
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        let active = keyboardSelected || (cell?.isHighlighted ?? false)
        (active ? NSColor.white.withAlphaComponent(0.10)
         : NSColor.white.withAlphaComponent(hovered ? 0.055 : 0.015)).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(active ? 0.17 : (hovered ? 0.07 : 0.025)).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let iconRect = CGRect(x: 12, y: (bounds.height - 28) / 2, width: 28, height: 28)
        appIcon?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor(white: 0.94, alpha: 1), .paragraphStyle: paragraph]
        let detail: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor(white: 0.62, alpha: 1), .paragraphStyle: paragraph]
        let width = max(1, bounds.width - 90)
        let nameY: CGFloat = isFlipped ? 6 : bounds.height - 23
        let detailY: CGFloat = isFlipped ? 25 : 7
        (appName as NSString).draw(in: CGRect(x: 54, y: nameY, width: width, height: 17), withAttributes: attributes)
        (documentName as NSString).draw(in: CGRect(x: 54, y: detailY, width: width, height: 15), withAttributes: detail)
        if active || hovered {
            let key = CGRect(x: bounds.width - 34, y: (bounds.height - 22) / 2, width: 24, height: 22)
            NSColor.white.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: key, xRadius: 5, yRadius: 5).fill()
            ("↵" as NSString).draw(in: key.offsetBy(dx: 6, dy: 2), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(white: 0.83, alpha: 1)])
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }
}
