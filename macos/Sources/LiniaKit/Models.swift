import Foundation

public struct LiniaError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct RouteRule: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case domain, application }
    public enum Mode: String, Codable, CaseIterable, Sendable { case direct, vpn, proxy }
    private var routing: Mode?
    public private(set) var proxyID: UUID?
    public var mode: Mode { routing ?? .direct }
    public let kind: Kind
    public let target: String
    public var id: String { kind.rawValue + ":" + target }

    public static func domain(_ input: String) throws -> Self {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: candidate), ["http", "https"].contains(url.scheme ?? ""),
              url.user == nil, url.password == nil, let host = url.host(percentEncoded: false) else {
            throw LiniaError("Введите адрес сайта, например example.ru.")
        }
        let ascii = URL(string: "https://" + host)?.host?.lowercased() ?? ""
        let domain = ascii.hasSuffix(".") ? String(ascii.dropLast()) : ascii
        guard validDomain(domain) else { throw LiniaError("Введите доменное имя сайта, например example.ru.") }
        return .init(kind: .domain, target: domain)
    }

    private static func validDomain(_ target: String) -> Bool {
        guard target.utf8.count <= 253, target.contains("."),
              target.range(of: #"^([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
                           options: .regularExpression) != nil else { return false }
        return true
    }

    public static func application(_ url: URL, mode: Mode = .direct, proxyID: UUID? = nil) throws -> Self {
        let path = url.resolvingSymlinksInPath().path
        let rule = Self(routing: mode, proxyID: proxyID, kind: .application, target: path)
        guard rule.isValid, Bundle(url: URL(fileURLWithPath: path))?.executableURL != nil else {
            throw LiniaError("Выберите установленное приложение Mac с расширением .app.")
        }
        return rule
    }

    public var title: String {
        switch kind {
        case .domain: return target
        case .application: return URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
        }
    }

    public var isValid: Bool {
        guard (mode == .proxy) == (proxyID != nil) else { return false }
        switch kind {
        case .domain: return mode == .direct && Self.validDomain(target)
        case .application:
            return target.hasPrefix("/") && target.lowercased().hasSuffix(".app")
                && target.utf8.count < 1536 && target.rangeOfCharacter(from: .controlCharacters) == nil
                && !target.contains(where: { ",*?".contains($0) })
        }
    }

    private var match: String {
        switch kind {
        case .domain: return "DOMAIN-SUFFIX,\(target)"
        case .application: return "PROCESS-PATH-WILDCARD,\(target)/*"
        }
    }

    public var engineRule: String {
        let outbound: String
        switch mode {
        case .direct: outbound = "DIRECT"
        case .vpn: outbound = Mihomo.group
        case .proxy: outbound = proxyID.map { Mihomo.group(for: $0) } ?? "REJECT"
        }
        return match + "," + outbound
    }

    var rejectRule: String { match + ",REJECT" }

    public func replacingRoute(_ mode: Mode, proxyID: UUID?) -> Self {
        Self(routing: mode, proxyID: proxyID, kind: kind, target: target)
    }
}

public struct VPNServer: Codable, Hashable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey { case name, type }

    public let name: String
    public let type: String
    public let region: String
    public let location: String
    public var id: String { name }

    public init(name: String, type: String) {
        self.name = name
        self.type = type
        region = Self.findRegion(name)
        let scalars = name.unicodeScalars.filter { !Self.symbols.contains($0) }
        location = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(name: fields.decode(String.self, forKey: .name), type: fields.decode(String.self, forKey: .type))
    }

    private static func findRegion(_ name: String) -> String {
        for character in name {
            let pair = character.unicodeScalars
            guard pair.count == 2, pair.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else { continue }
            let code = pair.map { String(Unicode.Scalar($0.value - 0x1F1E6 + 65)!) }.joined()
            if regionCodes.contains(code) { return code }
        }
        let normalized = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for (term, code) in regionTerms where normalized.range(of: term) != nil { return code }
        return ""
    }

    public var country: String {
        region.isEmpty ? "Другие локации" : Self.russian.localizedString(forRegionCode: region) ?? region
    }

    public var flag: String {
        region.unicodeScalars.compactMap { Unicode.Scalar($0.value - 65 + 0x1F1E6) }.map(String.init).joined()
    }

    public var displayName: String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = flag
        if !prefix.isEmpty && title.hasPrefix(prefix) {
            return title.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    private static let symbols = CharacterSet.symbols.union(.controlCharacters).union(.init(charactersIn: "\u{FE0F}"))
    private static let russian = Locale(identifier: "ru")
    private static let regionCodes = Set(Locale.Region.isoRegions.map(\.identifier))
    private static let regionTerms = makeRegionTerms()

    private static func makeRegionTerms() -> [(String, String)] {
        let cities = [
            "москва": "RU", "moscow": "RU", "франкфурт": "DE", "frankfurt": "DE",
            "берлин": "DE", "berlin": "DE", "хельсинки": "FI", "helsinki": "FI",
            "амстердам": "NL", "amsterdam": "NL", "стокгольм": "SE", "stockholm": "SE",
            "варшава": "PL", "warsaw": "PL", "таллин": "EE", "tallinn": "EE",
            "цюрих": "CH", "zurich": "CH", "лондон": "GB", "london": "GB",
            "париж": "FR", "paris": "FR", "нью-йорк": "US", "new york": "US",
            "сша": "US", "южная корея": "KR", "оаэ": "AE"
        ]
        let locales = [russian, Locale(identifier: "en")]
        let names = regionCodes.flatMap { code in
            locales.compactMap { locale -> (String, String)? in
                guard let country = locale.localizedString(forRegionCode: code), country.count >= 4 else { return nil }
                let normalized = country.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                return (normalized, code)
            }
        }
        // Prefer specific names, such as South Korea, over shorter names, such as Korea.
        return (Array(cities.map { ($0.key, $0.value) }) + names)
            .sorted { $0.0.count == $1.0.count ? ($0.0, $0.1) < ($1.0, $1.1) : $0.0.count > $1.0.count }
    }
}

public struct VPNCountry: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let flag: String
    public let servers: [VPNServer]

    public static func group(_ servers: [VPNServer]) -> [Self] {
        let groups = Dictionary(grouping: servers, by: \.region)
        var seen = Set<String>()
        return servers.compactMap { server in
            guard seen.insert(server.region).inserted, let members = groups[server.region] else { return nil }
            return Self(id: server.region, name: server.country, flag: server.flag, servers: members)
        }
    }

    public func bestDelay(in delays: [String: Int]) -> Int? {
        servers.lazy.compactMap { delays[$0.name] }.min()
    }

    public func matching(_ term: String) -> Self? {
        if term.isEmpty || name.localizedStandardContains(term) { return self }
        let filtered = servers.filter { $0.name.localizedStandardContains(term) }
        guard !filtered.isEmpty else { return nil }
        return Self(id: id, name: name, flag: flag, servers: filtered)
    }
}

public struct TunnelRequest: Codable {
    public enum Action: String, Codable { case status, stop, select, rules, ping }
    public var action: Action
    public var server: String?
    public var rules: [RouteRule]?
    public var globalVPN: Bool?
    public init(_ action: Action, server: String? = nil, rules: [RouteRule]? = nil, globalVPN: Bool? = nil) {
        self.action = action
        self.server = server
        self.rules = rules
        self.globalVPN = globalVPN
    }
}

public struct TunnelReply: Codable {
    public var ok: Bool
    public var server: String?
    public var delay: Int?
    public var error: String?
    public init(ok: Bool = true, server: String? = nil, delay: Int? = nil, error: String? = nil) {
        self.ok = ok
        self.server = server
        self.delay = delay
        self.error = error
    }
}

public struct TunnelSettings: Codable, Sendable {
    public struct Proxy: Codable, Sendable {
        public let id: UUID
        public let server: String
        public init(id: UUID, server: String) { self.id = id; self.server = server }
    }

    public var server: String
    public var rules: [RouteRule]
    public var globalVPN: Bool
    public var proxies: [Proxy]

    public init(server: String, rules: [RouteRule], globalVPN: Bool = true, proxies: [Proxy] = []) {
        self.server = server
        self.rules = rules
        self.globalVPN = globalVPN
        self.proxies = proxies
    }

    public func validate() throws {
        func validName(_ name: String) -> Bool {
            !name.isEmpty && name.utf8.count <= 2048 && name.rangeOfCharacter(from: .controlCharacters) == nil
        }
        let proxyIDs = Set(proxies.map(\.id))
        guard validName(server), rules.count <= 100, rules.allSatisfy(\.isValid),
              proxies.count <= 32, proxyIDs.count == proxies.count,
              proxies.allSatisfy({ validName($0.server) }), rules.compactMap(\.proxyID).allSatisfy(proxyIDs.contains) else {
            throw LiniaError("Сервер или правило маршрутизации имеют неподдерживаемый формат.")
        }
    }
}
