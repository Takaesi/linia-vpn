import AppKit
import CryptoKit
import Foundation
import LiniaKit
import Observation

@MainActor @Observable
final class AppModel {
    enum Page: String, CaseIterable {
        case connection, countries, speed, rules, profile, proxies

        var title: String {
            switch self {
            case .connection: return "Подключение"
            case .countries: return "Страны"
            case .speed: return "Скорость"
            case .rules: return "Маршруты"
            case .profile: return "Подписки"
            case .proxies: return "Прокси"
            }
        }

        var icon: String {
            switch self {
            case .connection: return "power"
            case .countries: return "globe.europe.africa"
            case .speed: return "gauge.with.dots.needle.67percent"
            case .rules: return "arrow.triangle.branch"
            case .profile: return "link"
            case .proxies: return "server.rack"
            }
        }
    }

    private struct Library: Codable, Sendable {
        var items: [Subscription]
        var active: UUID?
        var selections: [UUID: String]
    }

    private struct LoadedState: Sendable {
        var library = Library(items: [], active: nil, selections: [:])
        var rules: [RouteRule] = []
        var partial = false
    }

    private struct LatencyCache: Codable {
        let profileID: String
        let date: Date?
        let delays: [String: Int]
        let unavailable: Set<String>
        let countryMisses: [String: Int]?
    }

    var page: Page = .connection
    var error: String?
    var importError: String?
    var rulesError: String?
    var rules: [RouteRule] = []
    private(set) var isLoaded = false
    private var loading = false
    private(set) var profile: Subscription?
    private(set) var profiles: [Subscription] = []
    private var selections: [UUID: String] = [:]
    private var configuredProxyIDs: Set<UUID> = []
    private var rulesPaused = UserDefaults.standard.bool(forKey: "automaticRoutesPaused")
    private var didResumeOnLaunch = false
    private var homePingDates: [String: Date] = [:]
    private(set) var globalVPN = false
    private(set) var countries: [VPNCountry] = []
    private(set) var selected: VPNServer?
    private(set) var working = false
    private(set) var importing = false
    private(set) var savingRules = false
    private(set) var speedStatus = ""
    private(set) var speedResult: SpeedResult?
    private(set) var speedError: String?
    private(set) var pingStatus = ""
    private(set) var delays: [String: Int] = [:]
    private(set) var sortingDelays: [String: Int] = [:]
    private(set) var availability = CountryAvailability()
    private(set) var unavailable: Set<String> = []
    private var tunnel: TunnelAccess.Session?
    private var tunnelID: UUID? { tunnel?.id }

    private var speedTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var checkingCountries = false
    private var pingGeneration = UUID()
    private var lastCountryCheck: Date?
    private var profileID: String?
    private nonisolated static let pingIO = DispatchQueue(label: "local.linia.latency", qos: .utility, attributes: .concurrent)
    private var monitor: Task<Void, Never>?
    private let folder: URL

    var active: Bool { tunnelID != nil }
    var routingOnly: Bool { active && !globalVPN }
    var hasProtectedApps: Bool { rules.contains { $0.mode != .direct } }
    var proxies: [Subscription] { profiles.filter { $0.kind == .proxy } }
    var speedRunning: Bool { speedTask != nil }
    var pingRunning: Bool { pingTask != nil }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.folder = base.appendingPathComponent("Линия VPN", isDirectory: true)
    }

    func load() async {
        guard !isLoaded, !loading else { return }
        loading = true
        let files = (profileFile, libraryFile, rulesFile)
        let legacyServer = UserDefaults.standard.string(forKey: "selectedServer")
        let savedSelections = UserDefaults.standard.dictionary(forKey: "selectedServersByProfile") as? [String: String] ?? [:]
        let state = await Task.detached(priority: .userInitiated) {
            Self.readState(profile: files.0, library: files.1, rules: files.2, legacyServer: legacyServer)
        }.value
        profiles = state.library.items
        selections = state.library.selections
        for item in profiles {
            if let server = savedSelections[item.id.uuidString] { selections[item.id] = server }
        }
        adopt(profiles.first { $0.id == state.library.active } ?? profiles.first)
        rules = state.rules
        if state.partial { error = "Часть сохранённых настроек не удалось прочитать. Проверьте профиль и правила." }
        isLoaded = true
        loading = false
        await resumeRulesOnLaunch()
    }

    private nonisolated static func readState(profile: URL, library: URL, rules: URL, legacyServer: String?) -> LoadedState {
        var state = LoadedState()
        do {
            if FileManager.default.fileExists(atPath: library.path) {
                state.library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: library))
            } else if FileManager.default.fileExists(atPath: profile.path) {
                let existing = try JSONDecoder().decode(Subscription.self, from: Data(contentsOf: profile))
                state.library.items = [existing]
                state.library.selections[existing.id] = legacyServer
            }
        } catch {
            state.partial = true
        }
        do {
            if FileManager.default.fileExists(atPath: rules.path) {
                state.rules = try JSONDecoder().decode([RouteRule].self, from: Data(contentsOf: rules)).filter(\.isValid)
            }
        } catch { state.partial = true }
        return state
    }

    private var profileFile: URL { folder.appendingPathComponent("profile.json") }
    private var libraryFile: URL { folder.appendingPathComponent("profiles.json") }
    private var rulesFile: URL { folder.appendingPathComponent("rules.json") }
    private var latencyFile: URL { folder.appendingPathComponent("latency.json") }

    private nonisolated static func id(for profile: Subscription) -> String {
        SHA256.hash(data: profile.content).description
    }

    private func restoreLatency(for servers: [VPNServer]) {
        guard let data = try? Data(contentsOf: latencyFile),
              let cached = try? JSONDecoder().decode(LatencyCache.self, from: data),
              cached.profileID == profileID else { return }
        let regions = Set(countries.map(\.id))
        availability = CountryAvailability(misses: (cached.countryMisses ?? [:]).filter { regions.contains($0.key) })
        guard let date = cached.date, (0..<86400).contains(Date().timeIntervalSince(date)) else { return }
        let names = Set(servers.map(\.name))
        delays = cached.delays.filter { names.contains($0.key) && (1...65535).contains($0.value) }
        sortingDelays = delays
        unavailable = cached.unavailable.intersection(names)
        lastCountryCheck = date
        pingStatus = "Последний замер · " + date.formatted(date: .abbreviated, time: .shortened)
    }

    private func saveLatency() {
        guard let profileID else { return }
        let cached = LatencyCache(profileID: profileID, date: lastCountryCheck, delays: delays,
                                  unavailable: unavailable, countryMisses: availability.misses)
        if let data = try? JSONEncoder().encode(cached) { try? Self.persist(data, to: latencyFile) }
    }

    private nonisolated static func persist(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try writePrivate(data, to: file)
    }

    private func adopt(_ item: Subscription?) {
        profile = item
        profileID = item.map(Self.id)
        countries = VPNCountry.group(item?.servers ?? [])
        selected = item.flatMap { value in
            value.servers.first { $0.name == selections[value.id] } ?? value.servers.first
        }
        lastCountryCheck = nil
        delays.removeAll()
        sortingDelays.removeAll()
        unavailable.removeAll()
        availability = CountryAvailability()
        pingStatus = ""
        homePingDates.removeAll()
        if let item { restoreLatency(for: item.servers) }
    }

    private func storeLibrary(_ items: [Subscription], active id: UUID?) throws {
        try Self.persist(JSONEncoder().encode(Library(items: items, active: id, selections: selections)), to: libraryFile)
    }

    func importSubscription(_ value: String, replacing id: UUID? = nil) async -> Bool {
        await importProfile(replacing: id) { try await Subscriptions.fetch(value) }
    }

    func pasteProfile(_ value: String, as kind: Subscription.Kind? = nil) async -> Bool {
        await importProfile { try await Subscriptions.pasted(value, defaultKind: kind) }
    }

    func addProxy(_ value: ManualProxy) async -> Bool {
        await importProfile { try await Subscriptions.manual(value) }
    }

    func refresh(_ item: Subscription) async {
        guard let url = item.remoteURL else { return }
        _ = await importSubscription(url.absoluteString, replacing: item.id)
    }

    private func importProfile(replacing id: UUID? = nil,
                               load: () async throws -> Subscription) async -> Bool {
        guard !working, !importing else { return false }
        importing = true
        importError = nil
        defer { importing = false }
        do {
            let fresh = try await load()
            var items = profiles
            let existing = items.firstIndex { item in
                if let id { return item.id == id }
                if let url = fresh.remoteURL { return item.remoteURL == url }
                return item.kind == fresh.kind && item.content == fresh.content
            }
            let item: Subscription
            if let existing {
                let old = items[existing]
                item = old.replacing(with: fresh, keepConfig: active && old.id == profile?.id)
                items[existing] = item
            } else {
                guard items.count < 32 else { throw LiniaError("В библиотеке уже 32 профиля. Удалите один, чтобы добавить новый.") }
                items.append(fresh)
                item = fresh
            }
            let activeID = profile?.id ?? item.id
            let library = Library(items: items, active: activeID, selections: selections)
            let file = libraryFile
            let updatedID = try await Task.detached(priority: .userInitiated) {
                try Self.persist(JSONEncoder().encode(library), to: file)
                return activeID == item.id ? Self.id(for: item) : nil
            }.value
            profiles = items
            if activeID == item.id {
                if active || profileID == updatedID {
                    profile = item
                } else {
                    cancelSpeed()
                    cancelPings()
                    adopt(item)
                }
            }
            return true
        } catch {
            importError = error.localizedDescription
            return false
        }
    }

    func useProfile(_ item: Subscription) {
        guard !active, !working, !importing, item.id != profile?.id else { return }
        do {
            try storeLibrary(profiles, active: item.id)
            cancelSpeed()
            cancelPings()
            adopt(item)
            page = .connection
        } catch { importError = error.localizedDescription }
    }

    func removeProfile(_ item: Subscription) {
        guard !working, !importing, (!active || profile?.id != item.id),
              !rules.contains(where: { $0.proxyID == item.id }) else { return }
        let items = profiles.filter { $0.id != item.id }
        let next = profile?.id == item.id ? items.first : profile
        do {
            try storeLibrary(items, active: next?.id)
            profiles = items
            if profile?.id == item.id {
                cancelSpeed()
                cancelPings()
                adopt(next)
            }
        } catch { importError = error.localizedDescription }
    }

    func copyProfile(_ profile: Subscription) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let text = String(decoding: try encoder.encode(Subscription.Export(profile)), as: UTF8.self)
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        } catch {
            importError = error.localizedDescription
            return false
        }
    }

    func select(_ server: VPNServer) async {
        guard !working, !importing, !savingRules, selected != server else { return }
        working = true
        defer {
            working = false
            refreshHomePing()
        }
        do {
            if let path = tunnelID {
                cancelSpeed()
                _ = try await Task.detached {
                    try VPNServiceClient.perform(.init(.select, server: server.name), id: path)
                }.value
            }
            selected = server
            UserDefaults.standard.set(server.name, forKey: "selectedServer")
            if let profile {
                selections[profile.id] = server.name
                let saved = selections.filter { entry in profiles.contains { $0.id == entry.key } }
                UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: saved.map { ($0.key.uuidString, $0.value) }),
                                          forKey: "selectedServersByProfile")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func toggle() async {
        guard !working, !importing, !savingRules else { return }
        if active && globalVPN && !hasProtectedApps {
            await disconnect()
        } else {
            do {
                try await route(rules, global: !globalVPN)
                if hasProtectedApps { setRulesPaused(false) }
            } catch { self.error = error.localizedDescription }
        }
    }

    func resumeRulesOnLaunch() async {
        guard !didResumeOnLaunch else { return }
        didResumeOnLaunch = true
        if hasProtectedApps && !rulesPaused { await enableRules() }
    }

    func enableRules() async {
        guard hasProtectedApps, !working, !savingRules, !active else { return }
        do {
            try await route(rules, global: false)
            setRulesPaused(false)
        } catch { rulesError = error.localizedDescription }
    }

    func stopAllRoutes() async {
        setRulesPaused(true)
        await disconnect()
    }

    private func setRulesPaused(_ paused: Bool) {
        rulesPaused = paused
        UserDefaults.standard.set(paused, forKey: "automaticRoutesPaused")
    }

    private func route(_ routes: [RouteRule], global: Bool) async throws {
        guard let profile, let selected else {
            page = .profile
            throw LiniaError("Добавьте подписку или прокси для запуска маршрутов.")
        }
        working = true
        cancelSpeed()
        cancelPings()
        defer { working = false }
        if let path = tunnelID {
            let requested = Set(routes.compactMap(\.proxyID))
            guard requested.isSubset(of: configuredProxyIDs) else {
                throw LiniaError("Новый прокси будет доступен для правил после остановки и повторного запуска туннеля.")
            }
            _ = try await Task.detached {
                try VPNServiceClient.perform(.init(.rules, rules: routes, globalVPN: global), id: path, seconds: 16)
            }.value
        } else {
            let proxies = proxies
            let sources = proxies.compactMap { item in
                item.servers.first.map { TunnelSettings.Proxy(id: item.id, server: $0.name) }
            }
            let settings = TunnelSettings(server: selected.name, rules: routes, globalVPN: global, proxies: sources)
            let session = try await Task.detached(priority: .userInitiated) {
                try TunnelAccess.connect(profile: profile, settings: settings, profiles: proxies)
            }.value
            tunnel = session
            configuredProxyIDs = Set(sources.map(\.id))
            watch(session.id)
        }
        globalVPN = global
    }

    func disconnect() async {
        guard let path = tunnelID else { return }
        working = true
        cancelSpeed()
        cancelPings()
        defer { working = false }
        do {
            _ = try await Task.detached {
                try VPNServiceClient.perform(.init(.stop), id: path)
            }.value
            monitor?.cancel()
            tunnel = nil
            globalVPN = false
            configuredProxyIDs.removeAll()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func watch(_ path: UUID) {
        monitor?.cancel()
        monitor = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, self?.tunnelID == path else { return }
                if self?.working == true || self?.savingRules == true { continue }
                let healthy = await Task.detached {
                    (try? VPNServiceClient.perform(.init(.status), id: path)) != nil
                }.value
                failures = healthy ? 0 : failures + 1
                if failures >= 2, !Task.isCancelled, self?.tunnelID == path {
                    self?.tunnel = nil
                    self?.globalVPN = false
                    self?.configuredProxyIDs.removeAll()
                    self?.cancelSpeed()
                    self?.error = "Соединение с туннелем прервалось."
                    return
                }
            }
        }
    }

    func addRule(_ rule: RouteRule) async -> Bool {
        guard rule.isValid else { return false }
        if let existing = rules.firstIndex(where: { $0.id == rule.id }) {
            var updated = rules
            updated[existing] = rule
            return await saveRules(updated)
        }
        return await saveRules(rules + [rule])
    }

    func removeRule(_ rule: RouteRule) async {
        _ = await saveRules(rules.filter { $0.id != rule.id })
    }

    private func saveRules(_ updated: [RouteRule]) async -> Bool {
        guard !savingRules, !working, !importing, updated.count <= 100 else {
            rulesError = "Дождитесь окончания операции или удалите лишнее правило. Лимит — 100."
            return false
        }
        savingRules = true
        rulesError = nil
        defer { savingRules = false }
        let previous = rules
        let wasActive = active
        let wasGlobal = globalVPN
        let protectsApps = updated.contains { $0.mode != .direct }
        let start = !active && protectsApps && updated.contains { $0.mode != .direct && !previous.contains($0) }
        do {
            if wasActive || start { try await route(updated, global: wasGlobal) }
            do {
                try Self.persist(JSONEncoder().encode(updated), to: rulesFile)
            } catch {
                if wasActive { try? await route(previous, global: wasGlobal) }
                else if start { await disconnect() }
                throw error
            }
            rules = updated
            if start { setRulesPaused(false) }
            if routingOnly && !protectsApps { await disconnect() }
            return true
        } catch {
            rulesError = error.localizedDescription
            return false
        }
    }

    func refreshHomePing() {
        guard let server = selected, !working, !pingRunning else { return }
        if let date = homePingDates[server.name], Date().timeIntervalSince(date) < 30 { return }
        checkServer(server)
    }

    func testSpeed() {
        guard !speedRunning, !working, !savingRules else { return }
        speedResult = nil
        speedError = nil
        speedStatus = "Готовим измерение…"
        speedTask = Task { [weak self] in
            do {
                let result = try await SpeedCheck.measure { [weak self] status in
                    guard !Task.isCancelled else { return }
                    self?.speedStatus = status
                }
                guard !Task.isCancelled else { return }
                self?.speedResult = result
                self?.speedStatus = "Измерение завершено"
            } catch {
                guard !Task.isCancelled else { return }
                self?.speedStatus = ""
                self?.speedError = error.localizedDescription
            }
            self?.speedTask = nil
        }
    }

    func cancelSpeed() {
        speedTask?.cancel()
        speedTask = nil
        speedResult = nil
        speedStatus = ""
        speedError = nil
    }

    func checkCountriesIfNeeded() {
        if let date = lastCountryCheck, Date().timeIntervalSince(date) < 120 { return }
        checkCountries()
    }

    func checkCountries() {
        guard !checkingCountries, !working else { return }
        if pingRunning { cancelPings() }
        let measuredDelays = delays
        let targets = countries.compactMap { country -> LatencyBatch.Target? in
            guard !country.servers.isEmpty else { return nil }
            let misses = availability.misses[country.id, default: 0]
            let offset = (misses * 2) % country.servers.count
            let rotated = country.servers.dropFirst(offset) + country.servers.prefix(offset)
            let measured = country.servers.lazy.filter { measuredDelays[$0.name] != nil }.min {
                measuredDelays[$0.name, default: .max] < measuredDelays[$1.name, default: .max]
            }
            let preferred = misses == 0 && selected?.region == country.id ? selected : nil
            guard let primary = preferred ?? measured ?? rotated.first else { return nil }
            let fallback = rotated.first { $0.id != primary.id }
            return LatencyBatch.Target(primary: primary.name, fallback: fallback?.name, region: country.id)
        }
        measurePings(targets, countrySweep: true)
    }

    func checkServer(_ server: VPNServer) {
        measurePings([LatencyBatch.Target(primary: server.name, region: server.region)], countrySweep: false)
    }

    private func measurePings(_ targets: [LatencyBatch.Target], countrySweep: Bool) {
        guard let profile, !pingRunning, !working, !targets.isEmpty else { return }
        let path = tunnelID
        let generation = UUID()
        pingGeneration = generation
        checkingCountries = countrySweep
        let refreshing = countrySweep && !delays.isEmpty
        pingStatus = refreshing ? "Обновляем задержку по странам…" : (countrySweep ? "Измеряем задержку по странам…" : "Измеряем задержку…")

        pingTask = Task { [weak self] in
            do {
                let probe = path == nil ? try await CoreAccess.probes.get(profile.content) : nil
                var completed = 0
                var verified = 0
                var outcomes: [String: Bool] = [:]
                var buffered: [LatencyBatch.Sample] = []
                var displayedAt = ContinuousClock.now.advanced(by: .milliseconds(-60))
                @MainActor func publish() {
                    guard let self, !buffered.isEmpty else { return }
                    var delays = self.delays
                    var unavailable = self.unavailable
                    for sample in buffered {
                        switch sample.outcome {
                        case .response(let delay):
                            delays[sample.server] = delay
                            unavailable.remove(sample.server)
                        case .noResponse:
                            delays.removeValue(forKey: sample.server)
                            unavailable.insert(sample.server)
                        case .interrupted:
                            break
                        }
                    }
                    buffered.removeAll(keepingCapacity: true)
                    self.delays = delays
                    self.unavailable = unavailable
                    if countrySweep { self.pingStatus = "Страны: \(completed) из \(targets.count)" }
                    displayedAt = .now
                }
                await LatencyBatch.run(targets, measure: { name in
                    guard !Task.isCancelled else { return .interrupted }
                    return await withCheckedContinuation { continuation in
                        Self.pingIO.async {
                            do {
                                let delay: Int?
                                if let path {
                                    delay = try VPNServiceClient.perform(.init(.ping, server: name), id: path, seconds: 4).delay
                                } else if let probe {
                                    delay = try Mihomo.ping(name, at: probe.socket)
                                } else {
                                    continuation.resume(returning: .interrupted)
                                    return
                                }
                                continuation.resume(returning: delay.map(LatencyBatch.Outcome.response) ?? .noResponse)
                            } catch {
                                continuation.resume(returning: .interrupted)
                            }
                        }
                    }
                }, report: { sample, finished in
                    guard !Task.isCancelled, self?.pingGeneration == generation else { return }
                    buffered.append(sample)
                    if finished {
                        completed += 1
                        switch sample.outcome {
                        case .response:
                            verified += 1
                            outcomes[sample.region] = true
                        case .noResponse:
                            verified += 1
                            if countrySweep { outcomes[sample.region] = false }
                        case .interrupted:
                            break
                        }
                    }
                    if displayedAt.duration(to: .now) >= .milliseconds(60) { publish() }
                })
                if !Task.isCancelled, let self, self.pingGeneration == generation {
                    publish()
                    var availability = self.availability
                    for (region, replied) in outcomes { availability.record(region: region, replied: replied) }
                    self.availability = availability
                    self.sortingDelays = self.delays
                    if verified == 0 {
                        self.pingStatus = "Замер задержки прервался."
                    } else if countrySweep {
                        self.lastCountryCheck = Date()
                        self.pingStatus = "Проверено стран: \(verified) из \(targets.count)"
                    } else {
                        if let name = targets.first?.primary { self.homePingDates[name] = Date() }
                        self.pingStatus = ""
                    }
                    self.saveLatency()
                }
            } catch {
                if !Task.isCancelled, self?.pingGeneration == generation {
                    self?.pingStatus = "Не удалось запустить замер задержки."
                }
            }
            if self?.pingGeneration == generation {
                self?.checkingCountries = false
                self?.pingTask = nil
            }
        }
    }

    func cancelPings() {
        guard let pingTask else { return }
        pingGeneration = UUID()
        pingTask.cancel()
        self.pingTask = nil
        checkingCountries = false
        sortingDelays = delays
        pingStatus = ""
    }
}
