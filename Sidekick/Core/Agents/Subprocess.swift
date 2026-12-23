import Foundation

/// Runs command-line tools safely: output is read while the tool runs (a full pipe would block it forever),
/// there's always a time limit, and nothing is left running afterwards.
enum Subprocess {
    struct Output: Sendable {
        var status: Int32
        var data: Data
        var timedOut: Bool
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    /// Collects output from a pipe on whatever thread it arrives; keeps the first `limit` bytes and reads on past them.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var ended = false
        private let limit: Int
        init(limit: Int) { self.limit = limit }

        func attach(to handle: FileHandle) {
            handle.readabilityHandler = { [self] h in
                let d = h.availableData
                // The end of the output keeps calling this, as fast as it can, until the handler is removed.
                if d.isEmpty { h.readabilityHandler = nil }
                lock.lock(); defer { lock.unlock() }
                if d.isEmpty { ended = true; return }
                if data.count < limit { data.append(d.prefix(limit - data.count)) }
            }
        }
        var isDone: Bool { lock.lock(); defer { lock.unlock() }; return ended }
        var value: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    private static func make(_ path: String, _ args: [String], in folder: URL?) -> (Process, Pipe) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let folder { p.currentDirectoryURL = folder }
        let out = Pipe()
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice   // a tool that asks something must not wait for an answer
        return (p, out)
    }

    /// Ends the tool and everything it started (macOS gives each launched tool its own process group).
    private static func end(_ p: Process) {
        let pid = p.processIdentifier
        guard pid > 0, p.isRunning else { return }
        if getpgid(pid) == pid { kill(-pid, SIGTERM) }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            guard p.isRunning else { return }
            if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { kill(pid, SIGKILL) }
        }
    }

    /// Runs a tool without blocking a thread. Cancelling the task ends the tool too.
    static func run(_ path: String, _ args: [String], in folder: URL? = nil, timeout: TimeInterval,
                    limit: Int = 200_000, withErrors: Bool = false) async throws -> Output {
        let (p, out) = make(path, args, in: folder)
        p.standardError = withErrors ? out : FileHandle.nullDevice
        let collector = Collector(limit: limit)
        collector.attach(to: out.fileHandleForReading)
        defer { out.fileHandleForReading.readabilityHandler = nil }
        try p.run()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        do {
            while p.isRunning, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 30_000_000) }
        } catch {
            end(p)
            throw error
        }
        if p.isRunning {
            end(p)
            return Output(status: -1, data: collector.value, timedOut: true)
        }
        // The last bit of output can arrive just after the tool ends. Something it left running in the background
        // may keep the pipe open, so don't wait for the end for long.
        for _ in 0..<20 where !collector.isDone { try? await Task.sleep(nanoseconds: 15_000_000) }
        return Output(status: p.terminationStatus, data: collector.value, timedOut: false)
    }

    /// Runs a quick tool and waits for it. nil if it couldn't start or took too long.
    static func runAndWait(_ path: String, _ args: [String], in folder: URL? = nil, timeout: TimeInterval, limit: Int = 2_000_000) -> Output? {
        let (p, out) = make(path, args, in: folder)
        p.standardError = FileHandle.nullDevice
        let collector = Collector(limit: limit)
        collector.attach(to: out.fileHandleForReading)
        defer { out.fileHandleForReading.readabilityHandler = nil }
        let ended = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        guard (try? p.run()) != nil else { return nil }
        guard ended.wait(timeout: .now() + timeout) == .success else { end(p); return nil }
        for _ in 0..<20 where !collector.isDone { Thread.sleep(forTimeInterval: 0.005) }
        return Output(status: p.terminationStatus, data: collector.value, timedOut: false)
    }
}
