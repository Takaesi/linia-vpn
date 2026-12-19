import Darwin
import Foundation
import LiniaKit

private struct RunningTunnel {
    let id: UUID
    let folder: URL
    let core: Mihomo
    let device: String
    let servers: Set<String>
    var settings: TunnelSettings
    var heartbeat: TimeInterval = ProcessInfo.processInfo.systemUptime
}

private final class TunnelDaemon: NSObject, NSXPCListenerDelegate, VPNServiceProtocol, @unchecked Sendable {
    private let approval: VPNService.Approval
    private let control = DispatchQueue(label: "local.linia.vpn.control")
    private let pings = DispatchQueue(label: "local.linia.vpn.latency", qos: .utility, attributes: .concurrent)
    private let pingSlots = DispatchSemaphore(value: LatencyBatch.concurrency + 4)
    private var running: RunningTunnel?

    init(approval: VPNService.Approval) { self.approval = approval }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == approval.user else { return false }
        connection.exportedInterface = NSXPCInterface(with: VPNServiceProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func start(_ request: Data, reply: @escaping (Data) -> Void) {
        guard request.count <= VPNService.maxStartBytes else {
            respond(reply, error: TunnelLaunch.Failure.profile)
            return
        }
        control.async { [self] in
            do {
                let input = try JSONDecoder().decode(VPNService.Start.self, from: request)
                try input.validate()
                if let current = running {
                    if current.id == input.id { respond(reply, TunnelReply(server: current.settings.server)); return }
                    throw TunnelLaunch.Failure.locked
                }
                let session = try activate(input)
                running = session
                respond(reply, TunnelReply(server: session.settings.server))
            } catch { respond(reply, error: error) }
        }
    }

    func perform(_ request: Data, reply: @escaping (Data) -> Void) {
        guard request.count <= 256 * 1024 else { respond(reply, error: TunnelLaunch.Failure.configuration); return }
        control.async { [self] in
            do {
                let operation = try JSONDecoder().decode(VPNService.Operation.self, from: request)
                guard let current = running, current.id == operation.id else {
                    if operation.request.action == .stop { respond(reply, TunnelReply()); return }
                    throw TunnelLaunch.Failure.service
                }
                try update(operation.request, current: current, reply: reply)
            } catch { respond(reply, error: error) }
        }
    }

    private func respond(_ reply: (Data) -> Void, _ response: TunnelReply) {
        reply((try? JSONEncoder().encode(response)) ?? Data())
    }

    private func respond(_ reply: (Data) -> Void, error: Error) {
        let reason = error is LiniaError || error is TunnelLaunch.Failure
            ? error.localizedDescription : TunnelLaunch.Failure.service.localizedDescription
        respond(reply, TunnelReply(ok: false, error: reason))
    }

    private func activate(_ input: VPNService.Start) throws -> RunningTunnel {
        let folder = try privateDirectory(prefix: "linia-tunnel")
        let engine = URL(fileURLWithPath: VPNService.installPath + "/mihomo")
        let names = (100...499).shuffled().map { "utun\($0)" }
        guard let device = names.first(where: { $0.withCString { if_nametoindex($0) == 0 } }) else {
            try? FileManager.default.removeItem(at: folder)
            throw TunnelLaunch.Failure.interface
        }
        let core = Mihomo(home: folder, executable: engine, device: device)
        do {
            try writePrivate(input.subscription, to: folder.appendingPathComponent("subscription"))
            for (id, file) in input.proxies {
                try writePrivate(file, to: folder.appendingPathComponent(Mihomo.provider(for: id)))
            }
            let settings = input.settings
            try core.configure(settings.rules, tunnel: false, globalVPN: settings.globalVPN, proxies: settings.proxies)
            try core.start()
            let ready = try? core.waitForServers(seconds: 7)
            guard let ready else { throw TunnelLaunch.Failure.profile }
            let servers = Set(ready.map(\.name))
            guard servers.contains(settings.server) else { throw TunnelLaunch.Failure.selection }
            do { try apply(settings, to: core) } catch { throw TunnelLaunch.Failure.configuration }
            for _ in 0..<18 {
                if if_nametoindex(device) != 0 { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            guard if_nametoindex(device) != 0 else { throw TunnelLaunch.Failure.interface }
            return RunningTunnel(id: input.id, folder: folder, core: core, device: device, servers: servers, settings: settings)
        } catch {
            core.stop()
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func update(_ request: TunnelRequest, current: RunningTunnel, reply: @escaping (Data) -> Void) throws {
        let core = current.core
        guard core.running, if_nametoindex(current.device) != 0 else {
            stop()
            throw TunnelLaunch.Failure.interface
        }
        running?.heartbeat = ProcessInfo.processInfo.systemUptime
        var selected = current.settings.server
        switch request.action {
        case .status:
            break
        case .stop:
            stop()
        case .select:
            guard let server = request.server, current.servers.contains(server) else {
                throw TunnelLaunch.Failure.selection
            }
            do {
                try core.select(server)
            } catch {
                if (try? core.select(selected)) == nil { stop() }
                throw error
            }
            running?.settings.server = server
            selected = server
        case .rules:
            guard let rules = request.rules else { throw TunnelLaunch.Failure.configuration }
            var proposed = current.settings
            proposed.rules = rules
            if let global = request.globalVPN { proposed.globalVPN = global }
            try proposed.validate()
            do {
                try apply(proposed, to: core)
            } catch {
                do { try apply(current.settings, to: core) } catch { stop() }
                throw error
            }
            running?.settings = proposed
        case .ping:
            guard let server = request.server, current.servers.contains(server) else {
                throw TunnelLaunch.Failure.selection
            }
            guard pingSlots.wait(timeout: .now()) == .success else {
                throw LiniaError("Выполняется другой замер задержки.")
            }
            let path = core.socket.path
            pings.async { [self] in
                defer { pingSlots.signal() }
                do { respond(reply, TunnelReply(delay: try Mihomo.ping(server, at: path))) }
                catch { respond(reply, error: LiniaError("Замер прервался.")) }
            }
            return
        }
        respond(reply, TunnelReply(server: selected))
    }

    private func apply(_ value: TunnelSettings, to core: Mihomo) throws {
        try core.configure(value.rules, globalVPN: value.globalVPN, proxies: value.proxies)
        try core.reload()
        _ = try core.waitForServers()
        try core.applySelection(value)
    }

    private func stop() {
        guard let session = running else { return }
        running = nil
        session.core.stop()
        try? FileManager.default.removeItem(at: session.folder)
    }

    func checkLease() {
        control.async { [self] in
            guard let session = running else { return }
            if !session.core.running || !session.device.withCString({ if_nametoindex($0) != 0 }) ||
                ProcessInfo.processInfo.systemUptime - session.heartbeat > 45 { stop() }
        }
    }

    func shutDown() {
        control.sync { stop() }
        exit(0)
    }
}

umask(0o077)
guard geteuid() == 0, let approval = VPNService.Approval.read() else { exit(78) }
private let daemon = TunnelDaemon(approval: approval)
let listener = NSXPCListener(machServiceName: VPNService.name)
listener.setConnectionCodeSigningRequirement(approval.requirement)
listener.delegate = daemon
listener.activate()

let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
    // A handler caught by this process is reset when the engine execs.
    Darwin.signal(number) { _ in }
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .utility))
    source.setEventHandler { daemon.shutDown() }
    source.resume()
    return source
}
let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
timer.schedule(deadline: .now() + 2, repeating: 2)
timer.setEventHandler { daemon.checkLease() }
timer.resume()
dispatchMain()
