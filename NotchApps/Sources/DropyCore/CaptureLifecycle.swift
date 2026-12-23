import Foundation

/// Why a capture cannot continue. Each case needs a different recovery, so they
/// are never collapsed into one generic error.
public enum CaptureFailure: Equatable, Sendable {
    /// Screen Recording is denied or was revoked for Dropy.
    case permissionDenied
    /// The selected window no longer exists; its app is still running.
    case sourceWindowClosed(applicationName: String)
    /// The selected window's process exited. A relaunch is a different process.
    case targetQuit(applicationName: String)
    /// The person ended capture from the system's screen-sharing controls.
    case stoppedFromSystemControls
    /// The stream stopped for another reason and did not recover.
    case streamInterrupted(code: Int)
    /// The window list could not be read.
    case windowListUnavailable(code: Int)
    /// Showing the window would mean capturing the screen or adding the hidden display
    /// while an app played video recently.
    case videoPlaying(applicationName: String)
    /// The window is on another desktop, and bringing it over needs the hidden display,
    /// which would stop the video `player` played recently.
    case stageWouldStopVideo(applicationName: String, player: String)
    /// Showing the window would need what Protect Video Playback turns off.
    case captureTurnedOff

    public var message: String {
        switch self {
        case .permissionDenied:
            "sidekick can't see your windows. allow screen recording for it in system settings, then choose again."
        case .sourceWindowClosed(let app):
            "that \(app) window closed. choose another one."
        case .targetQuit(let app):
            "\(app) quit. open it again, then choose a window."
        case .stoppedFromSystemControls:
            "you stopped the picture from the menu bar. choose a window to start again."
        case .streamInterrupted(let code):
            "the picture stopped (code \(code)). choose the window again."
        case .windowListUnavailable(let code):
            "couldn't read your windows (code \(code)). try again from the window menu."
        case .videoPlaying(let app):
            "showing this window here could stop the video in \(app). protected video won't play while the screen is captured or the hidden screen is on."
        case .stageWouldStopVideo(let app, let player):
            "\(app) is on another desktop. bringing it here needs the hidden screen, which would stop the video in \(player)."
        case .captureTurnedOff:
            "this window can't come here, and showing a picture of it is switched off in settings → apps in the notch."
        }
    }

    /// A log-safe name: no app names, window titles or captured content.
    public var diagnosticName: String {
        switch self {
        case .permissionDenied: "permissionDenied"
        case .sourceWindowClosed: "sourceWindowClosed"
        case .targetQuit: "targetQuit"
        case .stoppedFromSystemControls: "stoppedFromSystemControls"
        case .streamInterrupted(let code): "streamInterrupted(\(code))"
        case .windowListUnavailable(let code): "windowListUnavailable(\(code))"
        case .videoPlaying: "videoPlaying"
        case .stageWouldStopVideo: "stageWouldStopVideo"
        case .captureTurnedOff: "captureTurnedOff"
        }
    }

    /// Only a permission failure can be fixed in System Settings.
    public var opensPrivacySettings: Bool { self == .permissionDenied }

    /// A refusal to capture that the person can overrule for this opening.
    public var canCaptureAnyway: Bool {
        switch self {
        case .videoPlaying, .stageWouldStopVideo: true
        default: false
        }
    }

    /// The failure's button, if it has one.
    public var actionTitle: String? {
        if opensPrivacySettings { return "open privacy settings" }
        if case .stageWouldStopVideo = self { return "bring it anyway" }
        return canCaptureAnyway ? "show anyway" : nil
    }

    /// The failure for an error from starting or running a stream.
    public static func stream(domain: String, code: Int) -> CaptureFailure {
        switch CaptureErrorKind.classify(domain: domain, code: code) {
        case .permissionDenied: .permissionDenied
        case .stoppedFromSystemControls: .stoppedFromSystemControls
        case .windowListUnavailable: .windowListUnavailable(code: code)
        case .sourceMissing, .interrupted: .streamInterrupted(code: code)
        }
    }

    /// The failure for an error reading the window list: only a revoked permission is
    /// told apart from the list being unavailable.
    public static func catalog(domain: String, code: Int) -> CaptureFailure {
        CaptureErrorKind.classify(domain: domain, code: code) == .permissionDenied
            ? .permissionDenied : .windowListUnavailable(code: code)
    }
}

/// Visibility facts must not conflate another display with a hidden/minimized app.
public enum SourceVisibility: Equatable, Sendable {
    case available
    case hidden
    case notReportedOnScreen
    case unknown

    public static func resolve(appHidden: Bool, serverOnScreen: Bool?, captureOnScreen: Bool) -> SourceVisibility {
        if appHidden { return .hidden }
        if let serverOnScreen { return serverOnScreen ? .available : .notReportedOnScreen }
        return captureOnScreen ? .available : .unknown
    }
    public func message(applicationName app: String) -> String {
        switch self {
        case .available: return ""
        case .hidden: return "\(app) is hidden"
        case .notReportedOnScreen: return "\(app)'s window isn't on this desktop"
        case .unknown: return "can't tell whether \(app)'s window is showing"
        }
    }
}

/// Overlay lifecycle. A failure keeps its reason until the person makes a new choice.
public enum CapturePhase: Equatable, Sendable {
    case closed
    case selecting
    case starting(applicationName: String)
    case viewing
    /// The window exists but is minimized, hidden or on another Space, so
    /// ScreenCaptureKit is not delivering new frames.
    case paused(applicationName: String)
    case sourceVisibility(applicationName: String, visibility: SourceVisibility)
    /// Moving the real window into the overlay; a cover hides it until it is in place.
    case docking(applicationName: String)
    /// The real window is in the overlay and its app is in front.
    case docked
    /// The window stays on Dropy's Stage and is streamed into the overlay, with the
    /// pointer handed over to it and its app in front (over a full-screen app).
    case live
    /// The window is on another desktop or in full screen, where Dropy cannot bring
    /// it; a way to go there is shown.
    case dockedElsewhere(applicationName: String)
    case failed(CaptureFailure)

    /// A stream is starting or running for the current selection.
    public var isCapturing: Bool {
        switch self {
        case .starting, .viewing, .paused, .sourceVisibility: true
        default: false
        }
    }

    /// The real window is being docked, or is docked, instead of captured.
    public var isDocking: Bool {
        switch self {
        case .docking, .docked, .dockedElsewhere, .live: true
        default: false
        }
    }

    public var failure: CaptureFailure? {
        if case .failed(let failure) = self { return failure }
        return nil
    }

    /// A log-safe name: no app names, window titles or captured content.
    public var diagnosticName: String {
        switch self {
        case .closed: "closed"
        case .selecting: "selecting"
        case .starting: "starting"
        case .viewing: "viewing"
        case .paused: "paused"
        case .sourceVisibility: "sourceVisibility"
        case .docking: "docking"
        case .docked: "docked"
        case .live: "live"
        case .dockedElsewhere: "dockedElsewhere"
        case .failed(let failure): "failed.\(failure.diagnosticName)"
        }
    }

    public var message: String? {
        switch self {
        case .closed, .selecting: nil
        case .starting(let app): "starting \(app)…"
        case .viewing: "live picture"
        case .paused(let app):
            "waiting for a picture of \(app)"
        case .sourceVisibility(let app, let visibility):
            visibility.message(applicationName: app)
        case .docking(let app): "opening \(app)…"
        case .docked, .live: nil
        case .dockedElsewhere(let app): "\(app) is on another desktop or in full screen."
        case .failed(let failure): failure.message
        }
    }
}

/// How a stream error should be handled, derived only from its domain and code.
public enum CaptureErrorKind: Equatable, Sendable {
    case permissionDenied
    case stoppedFromSystemControls
    case windowListUnavailable
    /// The content went away; the caller re-resolves the window to tell a
    /// closed window from a quit app.
    case sourceMissing
    case interrupted

    public static let streamErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"

    // SCStreamError.Code raw values, kept here so classification stays testable
    // without ScreenCaptureKit.
    static let userDeclined = -3801
    static let applicationConnectionInvalid = -3804
    static let applicationConnectionInterrupted = -3805
    static let noMatchingApplicationContext = -3806
    static let noWindowList = -3813
    static let noCaptureSource = -3815
    static let userStopped = -3817

    public static func classify(domain: String, code: Int) -> CaptureErrorKind {
        guard domain == streamErrorDomain else { return .interrupted }
        switch code {
        case userDeclined: return .permissionDenied
        case userStopped: return .stoppedFromSystemControls
        case noWindowList: return .windowListUnavailable
        case applicationConnectionInvalid, applicationConnectionInterrupted,
             noMatchingApplicationContext, noCaptureSource:
            return .sourceMissing
        default: return .interrupted
        }
    }
}
