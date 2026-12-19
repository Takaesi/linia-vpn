import Foundation

public struct SubscriptionInfo: Codable, Equatable, Sendable {
    public var title: String?
    public var notice: String?
    public var used: UInt64?
    public var limit: UInt64?
    public var expires: Date?
    public var checked: Date?

    public var remaining: UInt64? {
        guard let used, let limit else { return nil }
        return limit > used ? limit - used : 0
    }

    public init(headers: [String: String], body: Data, now: Date = Date()) {
        var fields: [String: String] = [:]
        let names = ["profile-title", "announce", "subscription-userinfo"]
        if let source = String(data: body, encoding: .utf8) {
            let text = Self.decodeBase64(source) ?? source
            for line in text.prefix(16_384).split(whereSeparator: \.isNewline).prefix(80) {
                guard line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
                let key = line[line.index(after: line.startIndex)..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if names.contains(key) { fields[key] = String(line[line.index(after: colon)...]) }
            }
        }
        for (key, value) in headers where names.contains(key.lowercased()) { fields[key.lowercased()] = value }
        title = Self.displayText(fields["profile-title"], maximum: 100)
        notice = Self.displayText(fields["announce"], maximum: 2000)
        if notice == "0" { notice = nil }
        if let usage = fields["subscription-userinfo"] {
            var values: [String: UInt64] = [:]
            for field in usage.split(separator: ";") {
                let pair = field.split(separator: "=", maxSplits: 1)
                if pair.count == 2, let value = UInt64(pair[1].trimmingCharacters(in: .whitespaces)) {
                    values[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = value
                }
            }
            if values["upload"] != nil || values["download"] != nil {
                let (sum, overflow) = (values["upload"] ?? 0).addingReportingOverflow(values["download"] ?? 0)
                used = overflow ? UInt64.max : sum
            }
            if let total = values["total"], total > 0 { limit = total }
            if let expire = values["expire"], expire > 0, expire < 253_402_300_800 {
                expires = Date(timeIntervalSince1970: TimeInterval(expire))
            }
        }
        checked = title != nil || notice != nil || used != nil || limit != nil || expires != nil ? now : nil
    }

    private static func displayText(_ input: String?, maximum: Int) -> String? {
        guard let value = input?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let decoded: String
        if value.lowercased().hasPrefix("base64:") {
            guard let text = decodeBase64(String(value.dropFirst(7))) else { return nil }
            decoded = text
        } else {
            decoded = value.removingPercentEncoding ?? value
        }
        let normalized = decoded.replacingOccurrences(of: "\r\n", with: "\n")
        let safe = String(String.UnicodeScalarView(normalized.unicodeScalars.filter {
            [9, 10, 0x200C, 0x200D].contains($0.value) || !CharacterSet.controlCharacters.contains($0)
        }))
        return safe.isEmpty ? nil : String(safe.prefix(maximum))
    }

    private static func decodeBase64(_ input: String) -> String? {
        var value = input.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = (4 - value.count % 4) % 4
        value += String(repeating: "=", count: padding)
        return Data(base64Encoded: value).flatMap { String(data: $0, encoding: .utf8) }
    }
}

public struct Subscription: Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case subscription, proxy }
    private static let legacyID = UUID(uuidString: "86DAEAF8-CF51-4773-92AF-47A51EBFE4BC")!
    private var key: UUID?
    private var style: Kind?
    public var id: UUID { key ?? Self.legacyID }
    public var kind: Kind { style ?? .subscription }

    public var source: String
    public var content: Data
    public var servers: [VPNServer]
    public var label: String?
    public var remoteURL: URL?
    public var info: SubscriptionInfo?
    public var title: String { label ?? info?.title ?? source }
    public var isLegacy: Bool { key == nil }

    public init(source: String, content: Data, servers: [VPNServer], kind: Kind = .subscription,
                label: String? = nil, remoteURL: URL? = nil, info: SubscriptionInfo? = nil) {
        key = UUID()
        style = kind
        self.source = source
        self.content = content
        self.servers = servers
        self.label = label
        self.remoteURL = remoteURL
        self.info = info
    }

    public func replacing(with fresh: Self, keepConfig: Bool) -> Self {
        var updated = self
        updated.source = fresh.source
        updated.remoteURL = fresh.remoteURL
        if let info = fresh.info, info.checked != nil { updated.info = info }
        if !keepConfig {
            updated.content = fresh.content
            updated.servers = fresh.servers
        }
        return updated
    }

    public struct Export: Codable {
        public let format: String
        public let name: String
        public let kind: Kind
        public let configuration: Data
        public let info: SubscriptionInfo?

        public init(_ profile: Subscription) {
            format = "linia-profile-v1"
            name = profile.title
            kind = profile.kind
            configuration = profile.content
            info = profile.info
        }
    }
}

public struct ManualProxy: Sendable {
    public enum Scheme: String, CaseIterable, Sendable { case http, https, socks5 }
    public let scheme: Scheme
    public let host: String
    public let port: Int
    public let user: String
    public let password: String
    public let name: String

    public static func portNumber(from value: String) -> Int? {
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}"))
        let digits = value.trimmingCharacters(in: edges)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), (1...65535).contains(number) else { return nil }
        return number
    }

    public init(scheme: Scheme, host: String, port: Int, user: String = "", password: String = "",
                name: String = "") throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrapped = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        guard !host.isEmpty, (1...65535).contains(port),
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !host.contains(where: { "/@?#".contains($0) }),
              let parsed = URL(string: "http://" + wrapped), parsed.port == nil,
              parsed.user == nil, parsed.password == nil, let normalized = parsed.host else {
            throw LiniaError("Укажите адрес прокси и порт от 1 до 65535.")
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let plainHost = normalized.trimmingCharacters(in: .init(charactersIn: "[]"))
        self.scheme = scheme
        self.host = plainHost
        self.port = port
        self.user = user
        self.password = password
        self.name = title.isEmpty ? plainHost + ":" + String(port) : title
    }

    public func configuration() throws -> Data {
        var node: [String: Any] = ["name": name, "server": host, "port": port,
                                   "type": scheme == .socks5 ? "socks5" : "http"]
        if scheme == .https { node["tls"] = true }
        if scheme == .socks5 { node["udp"] = true }
        if !user.isEmpty || !password.isEmpty {
            node["username"] = user
            node["password"] = password
        }
        return try JSONSerialization.data(withJSONObject: ["proxies": [node]], options: [.withoutEscapingSlashes])
    }
}
