import Foundation
import Observation

/// Owns MCP connections and exposes their tools to agents. Tools that aren't marked read-only ask first.
@MainActor
@Observable
final class MCPManager {
    enum Status: Equatable { case off, connecting, connected(Int), failed(String) }

    var servers: [MCPServerConfig] {
        didSet { save() }
    }
    private(set) var status: [UUID: Status] = [:]
    private var clients: [UUID: MCPClient] = [:]
    private(set) var agentTools: [AgentTool] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: "mcp.servers"), let s = try? JSONDecoder().decode([MCPServerConfig].self, from: d) {
            servers = s
        } else {
            servers = []
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(servers) { UserDefaults.standard.set(d, forKey: "mcp.servers") }
    }

    static func envAccount(_ id: UUID) -> String { "mcp-env-\(id.uuidString)" }

    func env(for id: UUID) -> String { Keychain.get(Self.envAccount(id)) ?? "" }

    /// "KEY=value" lines, stored in the Keychain (tokens never touch UserDefaults).
    func setEnv(_ text: String, for id: UUID) { Keychain.set(text, for: Self.envAccount(id)) }

    nonisolated static func parseEnv(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = v }
        }
        return out
    }

    func connectAll() {
        for s in servers where s.enabled { connect(s) }
    }

    func connect(_ s: MCPServerConfig) {
        status[s.id] = .connecting
        let client = MCPClient(config: s, env: Self.parseEnv(env(for: s.id)))
        Task {
            await clients[s.id]?.disconnect()
            clients[s.id] = client
            do {
                try await withTimeout(45) { try await client.connect() }
                let tools = await client.tools
                guard clients[s.id] === client else { await client.disconnect(); return }   // removed or changed meanwhile
                status[s.id] = .connected(tools.count)
            } catch {
                await client.disconnect()
                guard clients[s.id] === client else { return }
                status[s.id] = .failed(error.localizedDescription)
                clients[s.id] = nil
            }
            await rebuildTools()
        }
    }

    func remove(_ s: MCPServerConfig) {
        Task { await clients[s.id]?.disconnect() }
        clients[s.id] = nil
        status[s.id] = nil
        Keychain.delete(Self.envAccount(s.id))
        servers.removeAll { $0.id == s.id }
        Task { await rebuildTools() }
    }

    func disconnectAll() {
        for c in clients.values { Task { await c.disconnect() } }
    }

    /// JSON is only text, numbers, lists and dictionaries of those, which are all safe to hand around.
    private static func sendable(_ json: [String: Any]) -> [String: any Sendable] {
        func convert(_ v: Any) -> any Sendable {
            switch v {
            case let s as String: return s
            case let n as NSNumber: return n
            case let list as [Any]: return list.map(convert)
            case let d as [String: Any]: return sendable(d)
            default: return NSNull()
            }
        }
        return json.mapValues(convert)
    }

    private func rebuildTools() async {
        var out: [AgentTool] = []
        for s in servers {
            guard let client = clients[s.id] else { continue }
            for t in await client.tools {
                let schema = (try? JSONSerialization.jsonObject(with: t.inputSchemaJSON) as? [String: Any]) ?? [:]
                let sendable = Self.sendable(schema)
                let toolName = t.name
                // Two servers (or two long names) can end up with the same name, and the ai refuses a list with doubles.
                var name = MCPClient.toolName(server: s.name, tool: t.name), n = 2
                while out.contains(where: { $0.name == name }) {
                    name = String(MCPClient.toolName(server: s.name, tool: t.name).prefix(60)) + "_\(n)"
                    n += 1
                }
                out.append(AgentTool(
                    name: name,
                    description: "[\(s.name)] " + String(t.description.prefix(400)),
                    parameters: sendable,
                    requiresConfirmation: { _, _ in !t.readOnly },
                    run: { args, _ in
                        let r = try await client.call(tool: toolName, arguments: args)
                        return ToolResult(text: r.text, isError: r.isError)
                    }))
            }
        }
        agentTools = out
    }
}
