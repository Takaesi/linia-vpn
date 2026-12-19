import Foundation
import Security

@objc(LiniaVPNServiceProtocol)
public protocol VPNServiceProtocol {
    func start(_ request: Data, reply: @escaping (Data) -> Void)
    func perform(_ request: Data, reply: @escaping (Data) -> Void)
}

public enum VPNService {
    public static let name = "local.linia.vpn.service"
    public static let appIdentifier = "local.linia.vpn"
    public static let installPath = "/Library/PrivilegedHelperTools/" + name
    public static let jobPath = "/Library/LaunchDaemons/" + name + ".plist"
    public static let maxStartBytes = 32 * 1024 * 1024

    public struct Approval: Codable, Equatable, Sendable {
        public let user: UInt32
        public let requirement: String

        public init(user: UInt32, requirement: String) {
            self.user = user
            self.requirement = requirement
        }

        public static func read() -> Self? {
            let folder = URL(fileURLWithPath: installPath, isDirectory: true)
            let file = folder.appendingPathComponent("approval.json")
            for url in [folder, file] {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                      attributes[.ownerAccountID] as? Int == 0,
                      let mode = attributes[.posixPermissions] as? Int, mode & 0o022 == 0 else { return nil }
            }
            guard let data = try? Data(contentsOf: file), data.count < 4096,
                  let approval = try? JSONDecoder().decode(Self.self, from: data), approval.user != 0,
                  !approval.requirement.isEmpty else { return nil }
            return approval
        }
    }

    public struct Start: Codable, Sendable {
        public let id: UUID
        public let subscription: Data
        public let settings: TunnelSettings
        public let proxies: [UUID: Data]

        public init(id: UUID, subscription: Data, settings: TunnelSettings, proxies: [UUID: Data]) {
            self.id = id
            self.subscription = subscription
            self.settings = settings
            self.proxies = proxies
        }

        public func validate() throws {
            try settings.validate()
            guard (1...subscriptionLimit).contains(subscription.count),
                  Set(settings.proxies.map(\.id)) == Set(proxies.keys),
                  proxies.values.allSatisfy({ (1...subscriptionLimit).contains($0.count) }) else {
                throw TunnelLaunch.Failure.profile
            }
        }
    }

    public struct Operation: Codable {
        public let id: UUID
        public let request: TunnelRequest
        public init(id: UUID, request: TunnelRequest) {
            self.id = id
            self.request = request
        }
    }

    public static func currentRequirement() throws -> String {
        let flags = SecCSFlags(rawValue: 0)
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf(flags, &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, flags, &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              values[kSecCodeInfoIdentifier as String] as? String == appIdentifier else {
            throw TunnelLaunch.Failure.setup
        }
        let identity = "identifier \"\(appIdentifier)\""
        if let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
           team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) {
            let text = identity + " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            var requirement: SecRequirement?
            if SecRequirementCreateWithString(text as CFString, flags, &requirement) == errSecSuccess,
               let requirement, SecCodeCheckValidity(code, flags, requirement) == errSecSuccess { return text }
        }
        guard let hash = values[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else {
            throw TunnelLaunch.Failure.setup
        }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        let text = identity + " and cdhash H\"\(hex)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, flags, &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw TunnelLaunch.Failure.setup
        }
        return text
    }
}

public enum VPNServiceClient {
    private static let transport = ServiceConnection()

    public static func start(_ request: VPNService.Start) throws -> TunnelReply {
        try request.validate()
        let body = try JSONEncoder().encode(request)
        guard body.count <= VPNService.maxStartBytes else {
            throw LiniaError("Общий размер профиля и прокси слишком велик для службы VPN.")
        }
        return try call(body, seconds: 28, starting: true)
    }

    public static func perform(_ request: TunnelRequest, id: UUID, seconds: Int = 10) throws -> TunnelReply {
        let body = try JSONEncoder().encode(VPNService.Operation(id: id, request: request))
        return try call(body, seconds: seconds, starting: false)
    }

    private static func call(_ data: Data, seconds: Int, starting: Bool) throws -> TunnelReply {
        let connection = transport.get()
        let result = PendingReply()
        guard let service = connection.remoteObjectProxyWithErrorHandler({ error in
            result.complete(.failure(error))
        }) as? VPNServiceProtocol else { throw TunnelLaunch.Failure.channel }

        let reply: (Data) -> Void = { result.complete(.success($0)) }
        if starting { service.start(data, reply: reply) }
        else { service.perform(data, reply: reply) }
        guard result.ready.wait(timeout: .now() + Double(seconds)) == .success else {
            throw TunnelLaunch.Failure.timeout
        }
        guard let outcome = result.take(), let payload = try? outcome.get() else {
            throw TunnelLaunch.Failure.channel
        }
        let response = try JSONDecoder().decode(TunnelReply.self, from: payload)
        guard response.ok else { throw LiniaError(response.error ?? "Не удалось изменить туннель.") }
        return response
    }
}

private final class ServiceConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var current: NSXPCConnection?

    func get() -> NSXPCConnection {
        lock.withLock {
            if let current { return current }
            let connection = NSXPCConnection(machServiceName: VPNService.name, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: VPNServiceProtocol.self)
            connection.invalidationHandler = { [weak self, weak connection] in
                if let connection { self?.remove(connection) }
            }
            current = connection
            connection.resume()
            return connection
        }
    }

    private func remove(_ connection: NSXPCConnection) {
        lock.withLock {
            if current === connection { current = nil }
        }
    }
}

private final class PendingReply: @unchecked Sendable {
    let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<Data, Error>?

    func complete(_ value: Result<Data, Error>) {
        lock.withLock {
            guard result == nil else { return }
            result = value
            ready.signal()
        }
    }

    func take() -> Result<Data, Error>? { lock.withLock { result } }
}
