import Foundation
import Darwin

public let subscriptionLimit = 5 * 1024 * 1024

@discardableResult
public func command(_ executable: String, _ arguments: [String], quiet: Bool = false) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let stdout = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw LiniaError(quiet ? "Операция завершилась с ошибкой." : "Команда завершилась с кодом \(process.terminationStatus).")
    }
    return data
}

public func writePrivate(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    guard chmod(url.path, S_IRUSR | S_IWUSR) == 0 else {
        throw LiniaError("Не удалось ограничить доступ к локальному файлу.")
    }
}

public func privateDirectory(prefix: String) throws -> URL {
    var template = Array(("/private/tmp/" + prefix + ".XXXXXXXX").utf8CString)
    let path: String? = template.withUnsafeMutableBufferPointer { buffer in
        guard let bytes = buffer.baseAddress, let created = mkdtemp(bytes) else { return nil }
        return String(cString: created)
    }
    guard let path else { throw LiniaError("Не удалось создать временную папку.") }
    return URL(fileURLWithPath: path, isDirectory: true)
}

public final class Mihomo {
    private struct HTTPFailure: Error {
        let status: Int
    }

    public static let group = "LINIA"
    private let home: URL
    private let executable: URL
    public let configURL: URL
    public let socket: URL
    private var child: Process?
    private let device: String?

    public init(home: URL, executable: URL, device: String? = nil) {
        self.home = home
        self.executable = executable
        self.device = device
        self.configURL = home.appendingPathComponent("config.json")
        self.socket = home.appendingPathComponent("core.sock")
    }

    public var running: Bool { child?.isRunning == true }

    public static func provider(for id: UUID) -> String { "proxy-" + id.uuidString.lowercased() }
    public static func group(for id: UUID) -> String { "LINIA-" + id.uuidString.lowercased() }

    public func configure(_ rules: [RouteRule], tunnel: Bool = true, globalVPN: Bool = true,
                          proxies: [TunnelSettings.Proxy] = []) throws {
        let proxyIDs = Set(proxies.map(\.id))
        let allowed = rules.filter { $0.isValid && ($0.proxyID.map(proxyIDs.contains) ?? true) }
        // A protected application keeps its route even when a website has a direct exception.
        let protected = allowed.filter { $0.mode != .direct }
        let direct = allowed.filter { $0.mode == .direct }
        let routing = protected.flatMap { [$0.engineRule, $0.rejectRule] } + direct.map(\.engineRule)
        func selector(_ name: String, _ provider: String) -> [String: Any] {
            // Reject traffic until the requested outbound is selected.
            ["name": name, "type": "select", "use": [provider], "proxies": ["REJECT"]]
        }
        var providers = ["subscription": ["type": "file", "path": "./subscription"]]
        var groups = [selector(Self.group, "subscription")]
        for proxy in proxies {
            let provider = Self.provider(for: proxy.id)
            providers[provider] = ["type": "file", "path": "./" + provider]
            groups.append(selector(Self.group(for: proxy.id), provider))
        }
        var config: [String: Any] = [
            "log-level": "info",
            "allow-lan": false,
            "mode": "rule",
            "ipv6": true,
            "find-process-mode": "strict",
            "external-controller-unix": socket.path,
            "profile": ["store-selected": false, "store-fake-ip": false],
            "proxy-providers": providers,
            "proxy-groups": groups,
            "rules": routing + ["MATCH,\(globalVPN ? Self.group : "DIRECT")"]
        ]

        if tunnel, let device {
            config["tun"] = [
                "enable": true, "device": device, "stack": "mixed", "mtu": 1500,
                "auto-route": true, "auto-detect-interface": true, "strict-route": true,
                "dns-mode": "native", "dns-hijack": ["any:53", "tcp://any:53"],
                "inet6-address": ["fdfe:dcba:9876::1/126"]
            ] as [String: Any]
            config["sniffer"] = [
                "enable": true, "force-dns-mapping": true,
                "sniff": ["TLS": ["ports": [443]], "QUIC": ["ports": [443]], "HTTP": ["ports": [80]]]
            ] as [String: Any]
            config["dns"] = [
                "enable": true, "ipv6": true, "enhanced-mode": "fake-ip",
                "fake-ip-range": "198.18.0.1/16", "fake-ip-filter": ["+.local", "+.lan", "localhost"],
                "default-nameserver": ["1.1.1.1", "9.9.9.9"],
                "proxy-server-nameserver": ["https://1.1.1.1/dns-query"],
                "nameserver": ["https://1.1.1.1/dns-query", "https://dns.quad9.net/dns-query"]
            ] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
        try writePrivate(data, to: configURL)
    }

    public func start() throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-d", home.path, "-f", configURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        child = process
    }

    public func waitForServers(seconds: TimeInterval = 5) throws -> [VPNServer] {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if !running { break }
            // The controller can answer before the local subscription has been loaded.
            if let ready = try? servers(seconds: 1) { return ready }
            Thread.sleep(forTimeInterval: 0.045)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw LiniaError("Движок не смог загрузить серверы из подписки.")
    }

    public func stop() {
        guard let process = child, process.isRunning else { return }
        process.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    deinit { stop() }

    private func servers(seconds: Int, provider: String = "subscription") throws -> [VPNServer] {
        struct Provider: Decodable { let proxies: [VPNServer] }
        let result = try JSONDecoder().decode(Provider.self, from: api("/providers/proxies/" + provider, seconds: seconds))
        let reserved = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL", Self.group]
        let policyTypes: Set<String> = ["direct", "reject", "rejectdrop", "pass", "compatible",
                                         "relay", "urltest", "selector", "loadbalance", "fallback", "dns"]
        var seen = Set<String>()
        let servers = result.proxies.filter {
            !reserved.contains($0.name.uppercased()) && !policyTypes.contains($0.type.lowercased())
                && !$0.name.isEmpty && $0.name.utf8.count <= 2048
                && $0.name.rangeOfCharacter(from: .controlCharacters) == nil && seen.insert($0.name).inserted
        }
        guard !servers.isEmpty else { throw LiniaError("В ответе провайдера нет поддерживаемых VPN-серверов.") }
        return servers
    }

    public func select(_ server: String) throws {
        try assign(server, to: Self.group)
        try closeConnections()
    }

    private func assign(_ server: String, to group: String) throws {
        try api("/proxies/" + group, method: "PUT", json: ["name": server])
    }

    public func applySelection(_ settings: TunnelSettings) throws {
        // The controller may be ready while the additional providers are still loading.
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        for proxy in settings.proxies {
            let provider = Self.provider(for: proxy.id)
            while true {
                if let ready = try? servers(seconds: 1, provider: provider), ready.contains(where: { $0.name == proxy.server }) { break }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw LiniaError("Не удалось загрузить прокси для правила.") }
                Thread.sleep(forTimeInterval: 0.045)
            }
            try assign(proxy.server, to: Self.group(for: proxy.id))
        }
        try select(settings.server)
    }

    public func closeConnections() throws {
        try api("/connections", method: "DELETE")
    }

    public func reload() throws {
        try api("/configs?force=true", method: "PUT", json: ["path": configURL.path])
    }

    public static func ping(_ server: String, at socket: String, timeoutMillis: Int = 2000,
                            testURL: String = "http://cp.cloudflare.com/generate_204") throws -> Int? {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let escapedName = server.addingPercentEncoding(withAllowedCharacters: unreserved),
              let escapedURL = testURL.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw LiniaError("Имя сервера не поддерживается.")
        }
        let path = "/providers/proxies/subscription/\(escapedName)/healthcheck?timeout=\(timeoutMillis)&url=\(escapedURL)&expected=204"
        let data: Data
        do {
            data = try request(path, at: socket, seconds: (timeoutMillis + 999) / 1000 + 1,
                               limit: 32 * 1024)
        } catch let failure as HTTPFailure where [503, 504].contains(failure.status) {
            return nil
        }
        struct Delay: Decodable { let delay: Int }
        let delay = try JSONDecoder().decode(Delay.self, from: data).delay
        return delay > 0 ? delay : nil
    }

    @discardableResult
    private func api(_ path: String, method: String = "GET", json: [String: String]? = nil,
                     seconds: Int = 3) throws -> Data {
        let body = try json.map { try JSONEncoder().encode($0) }
        do {
            return try Self.request(path, at: socket.path, method: method, body: body,
                                    seconds: seconds, limit: 16 * 1024 * 1024)
        } catch is HTTPFailure {
            throw LiniaError("Движок не вернул результат.")
        }
    }

    private static func request(_ path: String, at socket: String, method: String = "GET", body: Data? = nil,
                                seconds: Int, limit: Int) throws -> Data {
        let connection = try LocalSocket.connect(to: socket, seconds: seconds)
        defer { connection.close() }
        var header = "\(method) \(path) HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n"
        if let body {
            header += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n"
        }
        var request = Data((header + "\r\n").utf8)
        if let body { request.append(body) }
        try connection.write(request)

        let response = try connection.read(limit: limit)
        guard let separator = response.range(of: Data("\r\n\r\n".utf8)),
              let header = String(data: response[..<separator.lowerBound], encoding: .utf8),
              let status = header.split(separator: " ", maxSplits: 2).dropFirst().first.flatMap({ Int($0) }) else {
            throw LiniaError("Движок не вернул результат.")
        }
        guard (200..<300).contains(status) else { throw HTTPFailure(status: status) }
        return Data(response[separator.upperBound...])
    }
}
