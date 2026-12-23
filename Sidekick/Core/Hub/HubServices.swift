import AppKit
@preconcurrency import AVFoundation
import CoreLocation
import Observation

// MARK: - Weather (Mac location → Open-Meteo, free, no account; refreshed every 30 min)

@MainActor
@Observable
final class WeatherService: NSObject, CLLocationManagerDelegate {
    struct Now: Equatable {
        var temp: Double
        var high: Double
        var low: Double
        var code: Int
        var city: String
        var updated: Date
    }

    private(set) var now: Now?
    private(set) var status: String = "loading weather…"

    /// README screenshots: sample weather, no location.
    func showDemo(_ n: Now) { now = n; status = "" }
    private let location = CLLocationManager()
    private var lastFix: CLLocation?
    private var timer: Timer?
    private var started = false

    func start() {
        if DemoMode.active { return }
        guard !started else { refreshIfStale(); return }
        started = true
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        if let cached = Self.loadCache() { now = cached }
        requestLocation()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestLocation() }
        }
    }

    func refreshIfStale() {
        if let n = now, Date().timeIntervalSince(n.updated) < 20 * 60 { return }
        requestLocation()
    }

    private func requestLocation() {
        switch location.authorizationStatus {
        case .notDetermined: location.requestWhenInUseAuthorization()
        case .denied, .restricted: status = "allow location for sidekick in privacy & security to see weather"
        default: location.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated { self.requestLocation() }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let loc = locs.last else { return }
        MainActor.assumeIsolated {
            self.lastFix = loc
            Task { await self.fetch(loc) }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { if self.now == nil { self.status = "couldn't find your location" } }
    }

    private func fetch(_ loc: CLLocation) async {
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code&daily=temperature_2m_max,temperature_2m_min&forecast_days=1&timezone=auto")!
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = j["current"] as? [String: Any], let daily = j["daily"] as? [String: Any] else { return }
            let city = (try? await CLGeocoder().reverseGeocodeLocation(loc).first?.locality) ?? now?.city
            now = Now(temp: cur["temperature_2m"] as? Double ?? 0,
                      high: (daily["temperature_2m_max"] as? [Double])?.first ?? 0,
                      low: (daily["temperature_2m_min"] as? [Double])?.first ?? 0,
                      code: cur["weather_code"] as? Int ?? 0, city: city ?? "", updated: Date())
            Self.saveCache(now!)
        } catch {
            if now == nil { status = "weather unavailable offline" }
        }
    }

    /// WMO weather code → (SF Symbol, short label).
    nonisolated static func describe(_ code: Int) -> (symbol: String, label: String) {
        switch code {
        case 0: ("sun.max.fill", "clear")
        case 1, 2: ("cloud.sun.fill", "partly cloudy")
        case 3: ("cloud.fill", "cloudy")
        case 45, 48: ("cloud.fog.fill", "fog")
        case 51...57: ("cloud.drizzle.fill", "drizzle")
        case 61...67, 80...82: ("cloud.rain.fill", "rain")
        case 71...77, 85, 86: ("cloud.snow.fill", "snow")
        case 95...99: ("cloud.bolt.rain.fill", "storm")
        default: ("cloud.sun.fill", "—")
        }
    }

    private static func saveCache(_ n: Now) {
        UserDefaults.standard.set(["t": n.temp, "h": n.high, "l": n.low, "c": n.code, "city": n.city, "u": n.updated.timeIntervalSince1970],
                                  forKey: "hub.weather")
    }

    private static func loadCache() -> Now? {
        guard let d = UserDefaults.standard.dictionary(forKey: "hub.weather") else { return nil }
        return Now(temp: d["t"] as? Double ?? 0, high: d["h"] as? Double ?? 0, low: d["l"] as? Double ?? 0, code: d["c"] as? Int ?? 0,
                   city: d["city"] as? String ?? "", updated: Date(timeIntervalSince1970: d["u"] as? Double ?? 0))
    }
}

// MARK: - Clipboard history (memory only, last 50 texts, never passwords)

@MainActor
@Observable
final class ClipboardHistory {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var app: String?
        var date: Date
    }

    private(set) var items: [Item] = []
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    static let limit = 50

    /// Markers password managers and macOS put on secrets / throwaway copies (nspasteboard.org).
    nonisolated static let privateTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "Pasteboard generator type",
    ]

    func start() {
        guard timer == nil else { return }
        // macOS has no "clipboard changed" notification; checking a counter twice a second is the standard, cheap way.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        let types = Set((pb.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: Self.privateTypes), let s = pb.string(forType: .string) else { return }
        add(s, app: NSWorkspace.shared.frontmostApplication?.localizedName)
    }

    func add(_ raw: String, app: String? = nil) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count < 20_000, !ComputerUse.looksSensitive(s) else { return }
        items.removeAll { $0.text == s }
        items.insert(Item(text: s, app: app, date: Date()), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    func copy(_ item: Item) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        lastChange = pb.changeCount
        items.removeAll { $0.id == item.id }
        items.insert(Item(text: item.text, app: item.app, date: Date()), at: 0)
    }

    func remove(_ item: Item) { items.removeAll { $0.id == item.id } }
    func clear() { items = [] }
}

// MARK: - Snippets (saved texts, copied with one click)

@MainActor
@Observable
final class SnippetStore {
    struct Snippet: Identifiable, Codable, Equatable {
        var id = UUID()
        var title: String
        var text: String
        var symbol: String = "text.alignleft"
    }

    private(set) var items: [Snippet] = [] { didSet { save() } }

    init() {
        if let d = UserDefaults.standard.data(forKey: "hub.snippets"), let s = try? JSONDecoder().decode([Snippet].self, from: d) { items = s }
    }

    func add(title: String, text: String) {
        let t = title.trimmingCharacters(in: .whitespaces), body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        items.append(Snippet(title: t.isEmpty ? String(body.prefix(24)) : t, text: body, symbol: Self.symbol(for: t + " " + body)))
    }

    func update(_ s: Snippet) { if let i = items.firstIndex(where: { $0.id == s.id }) { items[i] = s } }
    func remove(_ s: Snippet) { items.removeAll { $0.id == s.id } }
    func removeAll() { items = [] }

    func copy(_ s: Snippet) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s.text, forType: .string)
    }

    nonisolated static func symbol(for text: String) -> String {
        let t = text.lowercased()
        if t.contains("address") || t.contains("street") || t.contains("road") { return "house.fill" }
        if t.contains("phone") || t.contains("+91") || t.contains("+1 ") { return "phone.fill" }
        if t.contains("http") || t.contains("www.") { return "link" }
        if t.contains("@") && t.contains(".") { return "envelope.fill" }
        if t.contains("id") || t.contains("number") { return "person.text.rectangle" }
        return "text.alignleft"
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "hub.snippets") }
    }
}

// MARK: - Quick notes (stored on this Mac)

@MainActor
@Observable
final class QuickNotes {
    struct Note: Identifiable, Codable, Equatable {
        var id = UUID()
        var title: String
        var body: String
        var updated: Date = Date()
    }

    private(set) var notes: [Note] = [] { didSet { save() } }
    private let url: URL

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("quick-notes.json")
        if let d = try? Data(contentsOf: url) {
            if let n = try? JSONDecoder().decode([Note].self, from: d) { notes = n }
            // Unreadable: keep a copy, because the next note would be saved over it.
            else if !d.isEmpty { try? d.write(to: dir.appendingPathComponent("quick-notes-unreadable.json"), options: .atomic) }
        }
    }

    func sorted(search: String, newestFirst: Bool = true) -> [Note] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let hits = q.isEmpty ? notes : notes.filter { $0.title.lowercased().contains(q) || $0.body.lowercased().contains(q) }
        return hits.sorted { newestFirst ? $0.updated > $1.updated : $0.title.lowercased() < $1.title.lowercased() }
    }

    @discardableResult
    func create() -> Note {
        let n = Note(title: "new note", body: "")
        notes.insert(n, at: 0)
        return n
    }

    func update(_ n: Note) {
        guard let i = notes.firstIndex(where: { $0.id == n.id }) else { return }
        var m = n
        m.updated = Date()
        notes[i] = m
    }

    func remove(_ n: Note) { notes.removeAll { $0.id == n.id } }
    func removeAll() { notes = [] }

    private func save() {
        if let d = try? JSONEncoder().encode(notes) { try? d.write(to: url, options: .atomic) }
    }
}

// MARK: - Camera mirror (runs only while the card is visible)

@MainActor
final class CameraMirror: NSObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let photo = AVCapturePhotoOutput()
    private var configured = false
    /// The card is open. Asking for permission and starting take a while, and it may be closed again before they're
    /// done: the camera must never be left on then.
    private var wanted = false
    private let queue = DispatchQueue(label: "sidekick.camera", qos: .userInitiated)
    var onSaved: ((URL) -> Void)?

    func start() {
        wanted = true
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video), wanted else { return }
            if !configured { configure() }
            let s = session
            queue.async { if !s.isRunning { s.startRunning() } }   // one after the other, so a stop always wins
        }
    }

    func stop() {
        wanted = false
        let s = session
        queue.async { if s.isRunning { s.stopRunning() } }
    }

    private func configure() {
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .high
        if let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) {
            session.addInput(input)
        }
        if session.canAddOutput(photo) { session.addOutput(photo) }
        session.commitConfiguration()
        mirrorPreview()
    }

    /// Flips the preview so it works like a real mirror. The preview only has a connection to flip once the
    /// camera is attached, and on the first opening the card is on screen before that. So this runs both when
    /// the preview is made and when the camera is attached. Saved photos aren't flipped, so text in them reads right.
    func mirrorPreview() {
        for c in session.connections where c.videoPreviewLayer != nil && c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }

    /// For probes: attaches the camera without starting it (the light stays off).
    func attachForProbe() { if !configured { configure() } }

    /// Saves a photo to ~/Pictures/Sidekick.
    func snap() {
        guard session.isRunning else { return }
        photo.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto p: AVCapturePhoto, error: Error?) {
        guard let data = p.fileDataRepresentation() else { return }
        let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sidekick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = dir.appendingPathComponent("Photo \(f.string(from: Date())).jpg")
        try? data.write(to: url)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onSaved?(url) } }
    }
}

/// Everything the hub panel shows, created once.
@MainActor
final class HubServices {
    let weather = WeatherService()
    let clipboard = ClipboardHistory()
    let snippets = SnippetStore()
    let notes = QuickNotes()
    let camera = CameraMirror()
}
