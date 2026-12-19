import Foundation

public struct CountryAvailability: Sendable {
    public static let hideAfter = 5
    public private(set) var misses: [String: Int]

    public init(misses: [String: Int] = [:]) {
        self.misses = misses.filter { !$0.key.isEmpty && (1...Int.max / 2).contains($0.value) }
    }

    public var hiddenRegions: Set<String> {
        Set(misses.lazy.filter { $0.value >= Self.hideAfter }.map(\.key))
    }

    public mutating func record(region: String, replied: Bool) {
        guard !region.isEmpty else { return }
        if replied {
            misses.removeValue(forKey: region)
        } else {
            // Keep rotating through the provider's servers even after this country is hidden.
            misses[region] = min((misses[region] ?? 0) + 1, Int.max / 2)
        }
    }
}

public enum DirectorySort: String, CaseIterable {
    case subscription, latency, name, serverCount

    public func countries(_ countries: [VPNCountry], delays: [String: Int], availability: CountryAvailability) -> [VPNCountry] {
        switch self {
        case .subscription: return countries
        case .latency:
            let measured = countries.map { country in
                let failed = availability.misses[country.id, default: 0] > 0
                return (country, failed ? nil : country.bestDelay(in: delays))
            }
            return measured.sorted { ($0.1 ?? .max) < ($1.1 ?? .max) }.map(\.0)
        case .name:
            return countries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .serverCount:
            return countries.sorted { $0.servers.count > $1.servers.count }
        }
    }

    public func servers(_ servers: [VPNServer], delays: [String: Int]) -> [VPNServer] {
        switch self {
        case .subscription, .serverCount: return servers
        case .latency:
            return servers.sorted { delays[$0.name, default: .max] < delays[$1.name, default: .max] }
        case .name:
            let named = servers.map { ($0, $0.location) }
            return named.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
        }
    }
}
