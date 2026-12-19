import Foundation

public enum XrayImport {
    private typealias Object = [String: Any]

    public static func normalize(_ data: Data) throws -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let configs = json as? [Object] ?? (json as? Object).map { [$0] } ?? []
        guard configs.contains(where: { $0["outbounds"] is [Object] }) else { return nil }

        var nodes: [Object] = []
        var names = Set<String>()
        for config in configs {
            let outbounds = config["outbounds"] as? [Object] ?? []
            for outbound in outbounds {
                guard let node = convert(outbound, remarks: config["remarks"] as? String) else { continue }
                var item = node
                let base = item["name"] as? String ?? "Сервер"
                var name = base
                var suffix = 2
                while !names.insert(name).inserted {
                    name = base + " #\(suffix)"
                    suffix += 1
                }
                item["name"] = name
                nodes.append(item)
            }
        }
        guard !nodes.isEmpty else { throw LiniaError("В JSON нет совместимых серверов Xray. Используйте ссылку сервера или профиль Mihomo.") }
        return try JSONSerialization.data(withJSONObject: ["proxies": nodes], options: [.withoutEscapingSlashes])
    }

    private static func convert(_ item: Object, remarks: String?) -> Object? {
        guard let protocolName = item["protocol"] as? String,
              let settings = item["settings"] as? Object else { return nil }
        let isUUID = protocolName == "vless" || protocolName == "vmess"
        let listKey = isUUID ? "vnext" : "servers"
        guard let entry = (settings[listKey] as? [Object])?.first,
              let host = entry["address"] as? String, let port = entry["port"] as? Int,
              !host.isEmpty, (1...65535).contains(port) else { return nil }
        let title = [remarks, item["tag"] as? String].compactMap { $0 }.first { !$0.isEmpty } ?? host
        var node: Object = ["name": title, "server": host, "port": port, "type": protocolName, "udp": true]
        let user = (entry["users"] as? [Object])?.first
        switch protocolName {
        case "vless", "vmess":
            guard let user, let id = user["id"] as? String, UUID(uuidString: id) != nil else { return nil }
            node["uuid"] = id
            if protocolName == "vless" {
                guard (user["encryption"] as? String ?? "none") == "none" else { return nil }
                node["flow"] = user["flow"]
            } else {
                node["alterId"] = user["alterId"] ?? 0
                node["cipher"] = user["security"] ?? "auto"
            }
        case "trojan":
            guard let password = entry["password"] as? String, !password.isEmpty else { return nil }
            node["password"] = password
        case "shadowsocks":
            guard let cipher = entry["method"] as? String, let password = entry["password"] as? String else { return nil }
            node["type"] = "ss"
            node["cipher"] = cipher
            node["password"] = password
        case "socks", "http":
            node["type"] = protocolName == "socks" ? "socks5" : "http"
            node["username"] = user?["user"]
            node["password"] = user?["pass"]
        default:
            return nil
        }
        let stream = item["streamSettings"] as? Object ?? [:]
        let security = stream["security"] as? String ?? "none"
        switch security {
        case "none":
            if protocolName == "trojan" { return nil }
        case "tls", "reality":
            let options = stream[security + "Settings"] as? Object ?? [:]
            node["tls"] = true
            node[protocolName == "trojan" ? "sni" : "servername"] = options["serverName"]
            node["client-fingerprint"] = options["fingerprint"]
            if security == "tls" {
                node["skip-cert-verify"] = options["allowInsecure"] as? Bool ?? false
                node["alpn"] = options["alpn"]
            } else {
                guard protocolName == "vless",
                      let key = (options["publicKey"] ?? options["password"]) as? String, !key.isEmpty else { return nil }
                node["reality-opts"] = ["public-key": key, "short-id": options["shortId"] as? String ?? ""]
            }
        default:
            return nil
        }
        switch stream["network"] as? String ?? "tcp" {
        case "tcp", "raw":
            let tcp = (stream["rawSettings"] ?? stream["tcpSettings"]) as? Object
            let header = tcp?["header"] as? Object
            if (header?["type"] as? String ?? "none") != "none" { return nil }
        case "ws", "websocket":
            let ws = stream["wsSettings"] as? Object ?? [:]
            node["network"] = "ws"
            node["ws-opts"] = ["path": ws["path"] as? String ?? "/", "headers": ws["headers"] as? Object ?? [:]] as Object
        case "grpc":
            let grpc = stream["grpcSettings"] as? Object ?? [:]
            node["network"] = "grpc"
            node["grpc-opts"] = ["grpc-service-name": grpc["serviceName"] as? String ?? ""]
        default:
            return nil
        }
        return node
    }
}
