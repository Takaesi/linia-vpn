import CryptoKit
import Darwin
import Foundation
import LiniaKit

private class HTTPSRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String?
    init(host: String? = nil) { self.host = host }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              host == nil || host == url.host else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class LimitedDownload: HTTPSRedirects, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private var data = Data()
    private var response: URLResponse?
    private var continuation: AsyncThrowingStream<(Data, URLResponse), Error>.Continuation?

    init(limit: Int) { self.limit = limit; super.init() }

    func get(_ request: URLRequest, using config: URLSessionConfiguration) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, waiting) = AsyncThrowingStream<(Data, URLResponse), Error>.makeStream()
        continuation = waiting
        session.dataTask(with: request).resume()
        var iterator = stream.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        return result
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            complete(.success((Data(), response)))
            completionHandler(.cancel)
        } else if response.expectedContentLength > limit {
            complete(.failure(LiniaError("Подписка превышает 5 МБ.")))
            completionHandler(.cancel)
        } else {
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else {
            complete(.failure(LiniaError("Подписка превышает 5 МБ.")))
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { complete(.failure(error)) }
        else if let response { complete(.success((data, response))) }
        else { complete(.failure(URLError(.badServerResponse))) }
    }

    private func complete(_ result: Result<(Data, URLResponse), Error>) {
        let waiting = continuation
        continuation = nil
        switch result {
        case .success(let value):
            waiting?.yield(value)
            waiting?.finish()
        case .failure(let error):
            waiting?.finish(throwing: error)
        }
    }
}

enum Subscriptions {
    static func fetch(_ input: String) async throws -> Subscription {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^https\\:"#, with: "https:", options: .regularExpression)
        guard let url = URL(string: cleaned), url.scheme?.lowercased() == "https", let host = url.host,
              !host.isEmpty, url.user == nil, url.password == nil else {
            throw LiniaError("Вставьте полную HTTPS-ссылку на подписку.")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        config.httpShouldSetCookies = false
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("clash-verge/v2.5.10", forHTTPHeaderField: "User-Agent")
        request.setValue("application/yaml, text/yaml, text/plain, */*", forHTTPHeaderField: "Accept")
        let report: (Data, URLResponse)
        do {
            report = try await LimitedDownload(limit: subscriptionLimit).get(request, using: config)
        } catch let error as LiniaError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw LiniaError("Не удалось загрузить подписку. Проверьте ссылку и подключение к интернету.")
        }

        let (data, response) = report
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 || code == 404 {
                throw LiniaError("Ссылка недоступна. Скопируйте актуальную ссылку подписки у провайдера.")
            }
            throw LiniaError("Провайдер не отдал подписку. Проверьте ссылку и попробуйте ещё раз.")
        }
        guard !((http.mimeType ?? "").contains("text/html")) else {
            throw LiniaError("По ссылке открывается веб-страница. Скопируйте ссылку импорта для Clash или Mihomo.")
        }
        guard !data.isEmpty else { throw LiniaError("Провайдер прислал пустой профиль.") }
        let headers = ["subscription-userinfo", "profile-title", "announce"].reduce(into: [String: String]()) { values, key in
            values[key] = http.value(forHTTPHeaderField: key)
        }
        let info = SubscriptionInfo(headers: headers, body: data)
        let configuration = try XrayImport.normalize(data) ?? data
        return try await parsed(configuration, source: host, kind: .subscription, url: url, info: info)
    }

    static func pasted(_ input: String, defaultKind: Subscription.Kind? = nil) async throws -> Subscription {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LiniaError("Буфер обмена пуст.") }
        guard text.utf8.count <= subscriptionLimit * 2 else { throw LiniaError("Конфигурация слишком большая.") }
        let cleaned = text.replacingOccurrences(of: #"^https\\:"#, with: "https:", options: .regularExpression)
        if let url = URL(string: cleaned), let scheme = url.scheme?.lowercased() {
            if let proxyScheme = ManualProxy.Scheme(rawValue: scheme), let port = url.port,
               let host = url.host, scheme != "https" || url.user != nil || defaultKind == .proxy,
               url.path.isEmpty || url.path == "/" {
                return try await manual(ManualProxy(scheme: proxyScheme, host: host, port: port,
                                                    user: url.user(percentEncoded: false) ?? "",
                                                    password: url.password(percentEncoded: false) ?? "",
                                                    name: url.fragment?.removingPercentEncoding ?? ""))
            }
            if scheme == "https" && !text.contains(where: \.isNewline) { return try await fetch(text) }
        }

        let data = Data(text.utf8)
        if let exported = try? JSONDecoder().decode(Subscription.Export.self, from: data),
           exported.format == "linia-profile-v1" {
            return try await parsed(exported.configuration, source: "Импорт JSON", kind: exported.kind,
                                    label: exported.name, info: exported.info)
        }
        let configuration = try XrayImport.normalize(data) ?? data
        let info = SubscriptionInfo(headers: [:], body: data)
        let nodeSchemes = ["vless", "vmess", "trojan", "ss", "ssr", "hysteria2", "hy2", "tuic", "anytls"]
        let singleNode = !text.contains(where: \.isNewline) &&
            (URL(string: text)?.scheme.map { nodeSchemes.contains($0.lowercased()) } ?? false)
        let kind = defaultKind ?? (singleNode ? .proxy : .subscription)
        return try await parsed(configuration, source: kind == .proxy ? "Прокси" : "Импорт из буфера",
                                kind: kind, info: info)
    }

    static func manual(_ proxy: ManualProxy) async throws -> Subscription {
        try await parsed(proxy.configuration(), source: proxy.host, kind: .proxy, label: proxy.name)
    }

    private static func parsed(_ data: Data, source: String, kind: Subscription.Kind, label: String? = nil,
                               url: URL? = nil, info: SubscriptionInfo? = nil) async throws -> Subscription {
        guard !data.isEmpty, data.count <= subscriptionLimit else { throw LiniaError("Конфигурация превышает 5 МБ.") }
        let servers = try await CoreAccess.probes.get(data).servers
        if kind == .proxy && servers.count != 1 {
            throw LiniaError("Для отдельного прокси добавьте один сервер. Список из нескольких серверов можно добавить как подписку.")
        }
        return Subscription(source: source, content: data, servers: servers, kind: kind, label: label,
                            remoteURL: url, info: info)
    }
}

struct SpeedResult {
    let download: Double
    let upload: Double
    let latency: Double
}

enum SpeedCheck {
    static func measure(progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> SpeedResult {
        let host = "speed.cloudflare.com"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 35
        config.urlCache = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: HTTPSRedirects(host: host), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let base = URL(string: "https://" + host)!
        let clock = ContinuousClock()

        @Sendable func sample(bytes expected: Int, upload: Data? = nil) async throws -> Double {
            let path = upload != nil ? "__up" : "__down"
            var url = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            var query = [URLQueryItem(name: "cacheBust", value: UUID().uuidString)]
            if upload == nil { query.append(.init(name: "bytes", value: String(expected))) }
            url.queryItems = query
            var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData)
            let start = clock.now
            let count: Int
            let response: URLResponse
            if let upload {
                request.httpMethod = "POST"
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                let (data, uploadResponse) = try await session.upload(for: request, from: upload)
                count = data.count
                response = uploadResponse
            } else if expected == 0 {
                let (data, latencyResponse) = try await session.data(for: request)
                count = data.count
                response = latencyResponse
            } else {
                let (file, downloadResponse) = try await session.download(for: request)
                defer { try? FileManager.default.removeItem(at: file) }
                count = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
                response = downloadResponse
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LiniaError("Сервер измерения временно недоступен.")
            }
            guard upload != nil || count == expected else { throw LiniaError("Измерение прервалось.") }
            let duration = start.duration(to: clock.now).components
            return max(0.001, Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
        }

        let downloadSize = 10_000_000
        let uploadSize = 3_000_000
        do {
            await progress("Измеряем задержку…")
            _ = try await sample(bytes: 0)
            var roundTrips: [Double] = []
            for _ in 0..<3 { roundTrips.append(try await sample(bytes: 0)) }
            await progress("Измеряем загрузку…")
            let downloadTime = try await sample(bytes: downloadSize)
            await progress("Измеряем отдачу…")
            let uploadTime = try await sample(bytes: uploadSize, upload: Data(repeating: 0x37, count: uploadSize))
            return SpeedResult(download: Double(downloadSize) * 8 / downloadTime / 1e6,
                               upload: Double(uploadSize) * 8 / uploadTime / 1e6,
                               latency: roundTrips.sorted()[1] * 1000)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiniaError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw LiniaError("Тест скорости прервался. Проверьте соединение и попробуйте ещё раз.")
        }
    }
}

enum CoreAccess {
    static let probes = ProbeCache()
    private static let engine = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Mihomo")

    static func digest(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    final class Probe: @unchecked Sendable {
        private let folder: URL
        private let core: Mihomo
        let socket: String
        let servers: [VPNServer]
        var running: Bool { core.running }

        init(folder: URL, core: Mihomo, servers: [VPNServer]) {
            self.folder = folder
            self.core = core
            self.socket = core.socket.path
            self.servers = servers
        }

        deinit {
            let folder = self.folder
            let core = self.core
            DispatchQueue.global(qos: .utility).async {
                core.stop()
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    actor ProbeCache {
        private var entry: (content: Data, probe: Probe)?
        private var expires: Task<Void, Never>?

        func get(_ content: Data) throws -> Probe {
            try Task.checkCancellation()
            let probe: Probe
            if let entry, entry.content == content, entry.probe.running {
                probe = entry.probe
            } else {
                probe = try CoreAccess.openProbe(content: content)
                entry = (content, probe)
            }
            expires?.cancel()
            expires = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(25))
                    await self?.expire()
                } catch { }
            }
            return probe
        }

        private func expire() {
            if !Task.isCancelled { entry = nil }
        }

        func drop() {
            expires?.cancel()
            entry = nil
        }
    }

    private static func openProbe(content: Data) throws -> Probe {
        guard FileManager.default.isExecutableFile(atPath: engine.path) else {
            throw LiniaError("В приложении отсутствует движок Mihomo. Переустановите Линию из образа DMG.")
        }
        let folder = try privateDirectory(prefix: "linia-probe")
        let core = Mihomo(home: folder, executable: engine)
        do {
            try writePrivate(content, to: folder.appendingPathComponent("subscription"))
            try core.configure([])
            try core.start()
            return Probe(folder: folder, core: core, servers: try core.waitForServers())
        } catch {
            core.stop()
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

enum TunnelAccess {
    struct Session {
        let id: UUID
    }

    static func connect(profile: Subscription, settings: TunnelSettings, profiles: [Subscription]) throws -> Session {
        try settings.validate()
        var files: [UUID: Data] = [:]
        for proxy in settings.proxies {
            guard let source = profiles.first(where: { $0.id == proxy.id && $0.kind == .proxy }) else {
                throw LiniaError("Прокси для правила отсутствует.")
            }
            files[proxy.id] = source.content
        }
        let id = UUID()
        let input = VPNService.Start(id: id, subscription: profile.content, settings: settings, proxies: files)
        try input.validate()
        try ensureInstalled()
        _ = try VPNServiceClient.start(input)
        return Session(id: id)
    }

    private static func ensureInstalled() throws {
        let approval = VPNService.Approval(user: getuid(), requirement: try VPNService.currentRequirement())
        if VPNService.Approval.read() == approval { return }
        let stage = try privateDirectory(prefix: "linia-install")
        defer { try? FileManager.default.removeItem(at: stage) }
        let manifest = stage.appendingPathComponent("approval.json")
        let job = stage.appendingPathComponent("job.plist")
        try writePrivate(JSONEncoder().encode(approval), to: manifest)
        let plist: [String: Any] = [
            "Label": VPNService.name,
            "ProgramArguments": [VPNService.installPath + "/LiniaTunnel"],
            "MachServices": [VPNService.name: true],
            "AssociatedBundleIdentifiers": [VPNService.appIdentifier]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try writePrivate(data, to: job)
        let copies = [(manifest, "approval.json"), (job, "job.plist")]
        let operations = try copies.map { source, file in
            let hash = try CoreAccess.digest(source)
            return """
            /bin/cp -P \(shellQuote(source.path)) "$work/new/\(file)"
            /bin/test ! -L "$work/new/\(file)"
            /bin/test -f "$work/new/\(file)"
            actual=$(/usr/bin/shasum -a 256 "$work/new/\(file)")
            /bin/test "${actual%% *}" = "\(hash)"
            """
        }.joined(separator: "\n")

        let launchError = TunnelLaunch.errorPrefix
        let install = """
        set -eu
        umask 077
        dest=\(shellQuote(VPNService.installPath))
        plist=\(shellQuote(VPNService.jobPath))
        label=\(shellQuote("system/" + VPNService.name))
        for dir in /Library/PrivilegedHelperTools /Library/LaunchDaemons; do
            /bin/test ! -L "$dir"
            if [ ! -e "$dir" ]; then /usr/bin/install -d -o root -g wheel -m 755 "$dir"; fi
            /bin/test -d "$dir"
            /bin/test "$(/usr/bin/stat -f %u "$dir")" = 0
            mode=$(/usr/bin/stat -f %Lp "$dir")
            /bin/test $((0$mode & 022)) -eq 0
        done
        work=$(/usr/bin/mktemp -d /Library/PrivilegedHelperTools/.linia-install.XXXXXXXX)
        completed=0
        newdest=0
        newplist=0
        booked=0
        cleanup() {
            if [ "$completed" = 0 ]; then
                if [ "$newplist" = 1 ]; then
                    /bin/launchctl bootout "$label" >/dev/null 2>&1 || true
                    /bin/rm -f "$plist"
                fi
                if [ "$newdest" = 1 ]; then /bin/rm -rf "$dest"; fi
                if [ -e "$work/old" ]; then /bin/mv "$work/old" "$dest"; fi
                if [ -e "$work/old.plist" ]; then /bin/mv "$work/old.plist" "$plist"; fi
                if [ "$booked" = 1 ] && [ -f "$plist" ]; then
                    /bin/launchctl bootstrap system "$plist" >/dev/null 2>&1 || true
                fi
            fi
            /bin/rm -rf "$work"
        }
        trap cleanup EXIT
        /bin/mkdir -m 700 "$work/new"
        \(operations)
        /bin/cp -RP \(shellQuote(Bundle.main.bundlePath)) "$work/Линия VPN.app"
        verified="$work/Линия VPN.app"
        /bin/test ! -L "$verified"
        /bin/test ! -L "$verified/Contents"
        /usr/bin/codesign --verify --strict \(shellQuote("-R=" + approval.requirement)) "$verified"
        /usr/bin/codesign --verify --deep --strict "$verified"
        /bin/test ! -L "$verified/Contents/Helpers"
        /bin/test ! -L "$verified/Contents/Helpers/LiniaTunnel"
        /bin/test ! -L "$verified/Contents/Helpers/Mihomo"
        /usr/bin/install -o root -g wheel -m 755 "$verified/Contents/Helpers/LiniaTunnel" "$work/new/LiniaTunnel"
        /usr/bin/install -o root -g wheel -m 755 "$verified/Contents/Helpers/Mihomo" "$work/new/mihomo"
        /usr/sbin/chown -R root:wheel "$work/new"
        /bin/chmod 755 "$work/new" "$work/new/LiniaTunnel" "$work/new/mihomo"
        /bin/chmod 644 "$work/new/approval.json" "$work/new/job.plist"
        /bin/mv "$work/new/job.plist" "$work/job.plist"
        if /bin/launchctl print "$label" >/dev/null 2>&1; then
            /bin/launchctl bootout "$label"
            booked=1
        fi
        if [ -e "$dest" ]; then /bin/mv "$dest" "$work/old"; fi
        if [ -e "$plist" ]; then /bin/mv "$plist" "$work/old.plist"; fi
        /bin/mv "$work/new" "$dest"
        newdest=1
        /bin/mv "$work/job.plist" "$plist"
        newplist=1
        /bin/launchctl bootstrap system "$plist"
        completed=1
        /bin/echo "LINIA_SERVICE_INSTALLED"
        """
        let script = """
        on run argv
            try
                with timeout of 180 seconds
                    set resultText to do shell script (item 1 of argv) with administrator privileges
                    return resultText
                end timeout
            on error errorText number errorNumber
                if errorNumber is -128 or errorNumber is -60005 then return "\(launchError)authorization"
                return "\(launchError)setup"
            end try
        end run
        """
        let output = try command("/usr/bin/osascript", ["-e", script, install])
        guard String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "LINIA_SERVICE_INSTALLED",
              VPNService.Approval.read() == approval else {
            throw TunnelLaunch.reportedFailure(in: output)
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
