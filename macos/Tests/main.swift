import Foundation
import LiniaKit

private let testEngine = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LINIA_TEST_ENGINE"]
    ?? "/Applications/Линия VPN.app/Contents/Helpers/Mihomo")

private func check(_ condition: Bool, line: Int = #line) throws {
    guard condition else { throw LiniaError("Check failed at line \(line).") }
}

private func checkEqual<T: Equatable>(_ actual: T, _ expected: T, line: Int = #line) throws {
    guard actual == expected else { throw LiniaError("Check failed at line \(line): \(actual) != \(expected).") }
}

private func require<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw LiniaError("Expected value missing at line \(line).") }
    return value
}

private func checkThrows<T>(_ tested: @autoclosure () throws -> T, line: Int = #line) throws {
    do { _ = try tested() } catch { return }
    throw LiniaError("Expected error missing at line \(line).")
}

struct LiniaKitTests {
    func testVPNServiceRequest() throws {
        let id = try require(UUID(uuidString: "09C01789-BB8A-46B9-B909-2A46F9907CE4"))
        let configuration = Data("proxies: []".utf8)
        let settings = TunnelSettings(server: "test", rules: [], globalVPN: true,
                                      proxies: [.init(id: id, server: "proxy")])
        let input = VPNService.Start(id: UUID(), subscription: configuration,
                                     settings: settings, proxies: [id: configuration])
        let decoded = try JSONDecoder().decode(VPNService.Start.self, from: JSONEncoder().encode(input))
        try decoded.validate()
        try checkEqual(decoded.id, input.id)
        try checkEqual(decoded.proxies[id], configuration)
        try checkThrows(VPNService.Start(id: input.id, subscription: configuration,
                                         settings: settings, proxies: [:]).validate())
        let reason = Data("LINIA_START_ERROR:interface\r\nLINIA_START_ERROR:service".utf8)
        try checkEqual(TunnelLaunch.reportedFailure(in: reason), .interface)
        try checkEqual(TunnelLaunch.reportedFailure(in: Data("LINIA_START_ERROR:authorization".utf8)), .authorization)
        try checkEqual(TunnelLaunch.reportedFailure(in: Data()), .service)
    }

    func testPastedProxyPorts() throws {
        for value in ["10000", "10000\t", " 10000\r\n", "\u{200B}10000\u{FEFF}", "\u{00A0}10000"] {
            try checkEqual(ManualProxy.portNumber(from: value), 10000)
        }
        try checkEqual(ManualProxy.portNumber(from: "65535"), 65535)
        for value in ["", "\t", "0", "65536", "1 0000", "10\t000", "-1", "port 10000", "99999999999999999999999"] {
            try check(ManualProxy.portNumber(from: value) == nil)
        }
    }

    func testSubscriptionImports() throws {
        let notice = "⚡ Нет рекламы\n⭐ Работает Gemini\n👩‍💻 Тест"
        let metadata = SubscriptionInfo(headers: [
            "Profile-Title": "base64:" + Data("🔥 Quattro VPN".utf8).base64EncodedString(),
            "Announce": "base64:" + Data(notice.utf8).base64EncodedString(),
            "Subscription-Userinfo": "upload=1000000000; download=80000000000; total=3100000000000; expire=1800000000"
        ], body: Data())
        try checkEqual(metadata.title, "🔥 Quattro VPN")
        try checkEqual(metadata.notice, notice)
        try checkEqual(metadata.remaining, 3_019_000_000_000)
        try checkEqual(metadata.expires, Date(timeIntervalSince1970: 1_800_000_000))
        let legacy = Data(#"{"source":"example.test","content":"eA==","servers":[]}"#.utf8)
        let previous = try JSONDecoder().decode(Subscription.self, from: legacy)
        try check(previous.isLegacy)
        try checkEqual(previous.title, "example.test")
        let proxy = try ManualProxy(scheme: .socks5, host: "127.0.0.1", port: 1080, user: "fixture")
        let manual = try require(try JSONSerialization.jsonObject(with: proxy.configuration()) as? [String: [[String: Any]]])
        try checkEqual(manual["proxies"]?.first?["type"] as? String, "socks5")
        let xray = Data(#"{"remarks":"🇩🇪 Тест","outbounds":[{"protocol":"vless","settings":{"vnext":[{"address":"example.test","port":443,"users":[{"id":"00000000-0000-4000-8000-000000000000","flow":"xtls-rprx-vision"}]}]},"streamSettings":{"security":"reality","realitySettings":{"serverName":"example.test","publicKey":"fixtureKey","fingerprint":"chrome","shortId":"01"}}}]}"#.utf8)
        let json = try require(try XrayImport.normalize(xray))
        let converted = try require(try JSONSerialization.jsonObject(with: json) as? [String: [[String: Any]]])
        try checkEqual(converted["proxies"]?.first?["name"] as? String, "🇩🇪 Тест")
        try checkEqual(converted["proxies"]?.first?["servername"] as? String, "example.test")
    }

    func testApplicationRouting() throws {
        let app = try JSONDecoder().decode(RouteRule.self, from: Data(#"{"kind":"application","target":"/Applications/Example.app"}"#.utf8))
        try checkEqual(app.mode, .direct)
        let proxyID = UUID()
        let proxy = app.replacingRoute(.proxy, proxyID: proxyID)
        let direct = try RouteRule.domain("example.test")
        let proxySpec = TunnelSettings.Proxy(id: proxyID, server: "Sample Proxy")
        try TunnelSettings(server: "VPN", rules: [direct, proxy], globalVPN: false, proxies: [proxySpec]).validate()
        try checkThrows(try TunnelSettings(server: "VPN", rules: [proxy], globalVPN: false).validate())
        let folder = try privateDirectory(prefix: "linia-rule-test")
        defer { try? FileManager.default.removeItem(at: folder) }
        let core = Mihomo(home: folder, executable: testEngine)
        try core.configure([direct, proxy], globalVPN: false, proxies: [proxySpec])
        let configured = try require(try JSONSerialization.jsonObject(with: Data(contentsOf: core.configURL)) as? [String: Any])
        try checkEqual(configured["rules"] as? [String], [
            "PROCESS-PATH-WILDCARD,/Applications/Example.app/*," + Mihomo.group(for: proxyID),
            "PROCESS-PATH-WILDCARD,/Applications/Example.app/*,REJECT",
            "DOMAIN-SUFFIX,example.test,DIRECT",
            "MATCH,DIRECT"
        ])
    }

    func testCountryGrouping() throws {
        let germany = VPNServer(name: "🇩🇪 🎮 ⚡ Германия", type: "Vless")
        try checkEqual(germany.region, "DE")
        try checkEqual(germany.flag, "🇩🇪")
        try checkEqual(germany.country, "Германия")
        try checkEqual(VPNServer(name: "LTE Авто - Стокгольм", type: "Vless").region, "SE")
        try checkEqual(VPNServer(name: "JP-1", type: "Vless").region, "")
        let legacy = Data(#"{"name":"🇫🇮 Helsinki 3","type":"Vless"}"#.utf8)
        let finland = try JSONDecoder().decode(VPNServer.self, from: legacy)
        try checkEqual(finland.region, "FI")
        try checkEqual(finland.location, "Helsinki 3")
        let catalog = VPNCountry.group([germany, finland])
        try checkEqual(catalog.count, 2)
        try checkEqual(catalog.compactMap { $0.matching("Helsinki") }.first?.id, "FI")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(finland)) as? [String: String]
        try checkEqual(encoded, ["name": finland.name, "type": finland.type])
    }

    func testCountryDirectory() throws {
        let first = VPNServer(name: "🇸🇪 ⚡ Stockholm", type: "Vless")
        let second = VPNServer(name: "🇩🇪 🎮 Frankfurt", type: "Vless")
        let third = VPNServer(name: "🇸🇪 ⭐ Göteborg", type: "Vless")
        let fourth = VPNServer(name: "🇫🇮 Helsinki", type: "Vless")
        let servers = [first, second, third, fourth]
        let groups = VPNCountry.group(servers)
        let delays = [first.name: 120, second.name: 45, third.name: 82]
        try checkEqual(first.displayName, "⚡ Stockholm")
        try checkEqual(groups.map(\.id), ["SE", "DE", "FI"])
        try checkEqual(DirectorySort.subscription.servers(servers, delays: delays), servers)
        try checkEqual(DirectorySort.latency.servers(servers, delays: delays), [second, third, first, fourth])
        try checkEqual(DirectorySort.name.servers(servers, delays: delays), [second, third, fourth, first])

        var availability = CountryAvailability()
        try checkEqual(DirectorySort.latency.countries(groups, delays: delays, availability: availability).map(\.id), ["DE", "SE", "FI"])
        try checkEqual(DirectorySort.serverCount.countries(groups, delays: delays, availability: availability).map(\.id),
                       ["SE", "DE", "FI"])
        for _ in 0..<4 { availability.record(region: "DE", replied: false) }
        try check(availability.hiddenRegions.isEmpty)
        availability.record(region: "DE", replied: false)
        try checkEqual(availability.hiddenRegions, ["DE"])
        let visible = servers.filter { !availability.hiddenRegions.contains($0.region) }
        try checkEqual(visible, [first, third, fourth])
        let persisted = CountryAvailability(misses: availability.misses)
        try checkEqual(persisted.hiddenRegions, ["DE"])
        availability.record(region: "DE", replied: true)
        for _ in 0..<4 { availability.record(region: "DE", replied: false) }
        try check(availability.hiddenRegions.isEmpty)
        for _ in 0..<7 { availability.record(region: "", replied: false) }
        try check(availability.misses[""] == nil)
    }

    func testRouteRuleNormalizationAndInjectionRejection() throws {
        let domain = try RouteRule.domain(" https://sub.example.ru/path ")
        try checkEqual(domain.target, "sub.example.ru")
        try checkEqual(domain.engineRule, "DOMAIN-SUFFIX,sub.example.ru,DIRECT")
        try check(try RouteRule.domain("пример.рф").target.hasPrefix("xn--"))
        for value in ["*,DIRECT", "127.0.0.1", "https://user@example.com", "ftp://example.com", "localhost"] {
            try checkThrows(try RouteRule.domain(value))
        }
        let injected = Data(#"{"kind":"application","target":"/Applications/Toy,REJECT.app"}"#.utf8)
        let injectedRule = try JSONDecoder().decode(RouteRule.self, from: injected)
        try check(!injectedRule.isValid)
        try checkThrows(try TunnelSettings(server: "test", rules: [injectedRule]).validate())
    }

    func testProviderWrapperKeepsExternalConfigurationOutOfEngineConfig() throws {
        let folder = try privateDirectory(prefix: "linia-tests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let core = Mihomo(home: folder, executable: testEngine, device: "utun200")
        try core.configure([RouteRule.domain("example.ru")])
        let data = try Data(contentsOf: core.configURL)
        let json = try require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        try check(json["external-controller"] == nil)
        try check((json["external-controller-unix"] as? String)?.hasPrefix(folder.path) == true)
        try checkEqual(json["rules"] as? [String], ["DOMAIN-SUFFIX,example.ru,DIRECT", "MATCH,LINIA"])
        let groups = try require(json["proxy-groups"] as? [[String: Any]])
        try checkEqual(groups.first?["proxies"] as? [String], ["REJECT"])
        let tun = try require(json["tun"] as? [String: Any])
        try checkEqual(tun["device"] as? String, "utun200")
        try checkEqual(tun["auto-route"] as? Bool, true)
    }

    func testMihomoWithFixture() throws {
        guard ProcessInfo.processInfo.environment["LINIA_CORE_TEST"] == "1" else {
            print("Set LINIA_CORE_TEST=1 to run against Mihomo.")
            return
        }
        try check(FileManager.default.isExecutableFile(atPath: testEngine.path))
        let folder = try privateDirectory(prefix: "linia-core-test")
        defer { try? FileManager.default.removeItem(at: folder) }
        let listener = ProcessInfo.processInfo.environment["LINIA_HTTP_FIXTURE_PORT"].flatMap(UInt16.init)
        var fixture = """
        port: 0
        external-controller: 0.0.0.0:9099
        proxies:
          - {name: "🇩🇪 Frankfurt A", type: vless, server: 192.0.2.1, port: 443, uuid: 1c7497dc-ec31-4c54-943f-c61e5e9f4f28, udp: true, tls: true, servername: example.org}
          - {name: "🇫🇮 Helsinki B", type: hysteria2, server: 192.0.2.2, port: 443, password: fixture, sni: example.org}
        """
        if let listener {
            fixture += """

              - {name: "🇩🇪 Probe / #1", type: http, server: 127.0.0.1, port: \(listener)}
            """
        }
        try writePrivate(Data(fixture.utf8), to: folder.appendingPathComponent("subscription"))
        let core = Mihomo(home: folder, executable: testEngine)
        defer { core.stop() }
        try core.configure([])
        let validation = Process()
        validation.executableURL = testEngine
        validation.arguments = ["-t", "-d", folder.path, "-f", core.configURL.path]
        let tunnel = Mihomo(home: folder, executable: testEngine, device: "utun200")
        try tunnel.configure([])
        try validation.run()
        validation.waitUntilExit()
        try checkEqual(validation.terminationStatus, 0)
        try core.configure([])
        try core.start()
        let servers = try core.waitForServers()
        try checkEqual(Set(servers.map(\.region)), ["DE", "FI"])
        try core.select("🇩🇪 Frankfurt A")
        try core.configure([RouteRule.domain("example.org")])
        try core.reload()
        try core.select("🇫🇮 Helsinki B")
        if let listener {
            let delay = try require(try Mihomo.ping("🇩🇪 Probe / #1", at: core.socket.path, testURL: "http://example.test/generate_204"))
            try check(delay > 0 && delay < 1500)
            let noResponse = try Mihomo.ping("🇩🇪 Probe / #1", at: core.socket.path, testURL: "http://example.test/unavailable")
            try check(noResponse == nil)
            try checkThrows(try Mihomo.ping("missing node", at: core.socket.path, testURL: "http://example.test/generate_204"))
            let proxy = TunnelSettings.Proxy(id: UUID(), server: "Extra Proxy")
            let provider = folder.appendingPathComponent(Mihomo.provider(for: proxy.id))
            let manual = try ManualProxy(scheme: .http, host: "127.0.0.1", port: Int(listener), name: proxy.server)
            try writePrivate(try manual.configuration(), to: provider)
            let application = try JSONDecoder().decode(RouteRule.self, from: Data(#"{"kind":"application","target":"/Applications/Example.app"}"#.utf8))
            let settings = TunnelSettings(server: "🇩🇪 Frankfurt A",
                                          rules: [application.replacingRoute(.proxy, proxyID: proxy.id)],
                                          globalVPN: false, proxies: [proxy])
            try settings.validate()
            try core.configure(settings.rules, globalVPN: settings.globalVPN, proxies: settings.proxies)
            try core.reload()
            _ = try core.waitForServers()
            try core.applySelection(settings)
            let rules = try command("/usr/bin/curl", ["--disable", "--noproxy", "*", "--silent", "--fail",
                                    "--unix-socket", core.socket.path, "http://localhost/rules"])
            let state = String(decoding: rules, as: UTF8.self)
            try check(state.contains(Mihomo.group(for: proxy.id)) && state.contains("DIRECT") && state.contains("REJECT"))
            print("Engine distinguishes probe results and applies the dedicated proxy with a direct default route.")
        }
    }

    func testParallelLatency() async throws {
        actor Calls {
            var active = 0
            var peak = 0
            func measure(_ name: String) async -> LatencyBatch.Outcome {
                active += 1
                peak = max(active, peak)
                try? await Task.sleep(for: .milliseconds(95))
                active -= 1
                return name == "offline" ? .noResponse : (name == "interrupted" ? .interrupted : .response(95))
            }
        }

        let calls = Calls()
        let concurrency = LatencyBatch.concurrency
        let targets = (0..<(concurrency - 2)).map { LatencyBatch.Target(primary: "node-\($0)") }
            + [LatencyBatch.Target(primary: "offline", fallback: "reserve", region: "DE"),
               LatencyBatch.Target(primary: "interrupted", fallback: "unneeded", region: "PL")]
        let start = ContinuousClock.now
        var results: [String: Int] = [:]
        var finished = 0
        var germanyResults: [LatencyBatch.Outcome] = []
        await LatencyBatch.run(targets, measure: { await calls.measure($0) }, report: { sample, done in
            if case .response(let delay) = sample.outcome { results[sample.server] = delay }
            if done { finished += 1 }
            if sample.region == "DE" && done { germanyResults.append(sample.outcome) }
        })
        try checkEqual(await calls.peak, concurrency)
        try checkEqual(finished, concurrency)
        try checkEqual(results.count, concurrency - 1)
        try checkEqual(results["reserve"], 95)
        try check(results["unneeded"] == nil)
        try checkEqual(germanyResults, [.response(95)])
        print("\(concurrency)-country parallel test, including one fallback: \(start.duration(to: .now)).")
    }
}

do {
    let tests = LiniaKitTests()
    try tests.testVPNServiceRequest()
    try tests.testPastedProxyPorts()
    try tests.testSubscriptionImports()
    try tests.testApplicationRouting()
    try tests.testCountryGrouping()
    try tests.testCountryDirectory()
    try tests.testRouteRuleNormalizationAndInjectionRejection()
    try tests.testProviderWrapperKeepsExternalConfigurationOutOfEngineConfig()
    print("Country grouping, bypass validation and local engine configuration passed.")
    try await tests.testParallelLatency()
    try tests.testMihomoWithFixture()
    print("Local checks completed.")
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
