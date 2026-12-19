import Foundation

public enum LatencyBatch {
    public static let concurrency = 48

    public struct Target: Sendable {
        public let primary: String
        public let fallback: String?
        public let region: String

        public init(primary: String, fallback: String? = nil, region: String = "") {
            self.primary = primary
            self.fallback = fallback
            self.region = region
        }
    }

    public enum Outcome: Equatable, Sendable {
        case response(Int), noResponse, interrupted
    }

    public struct Sample: Sendable {
        public let server: String
        public let region: String
        public let outcome: Outcome
    }

    // Schedule one server per country first. Only retry a country after its first server times out.
    public static func run(
        _ targets: [Target],
        measure: @escaping @Sendable (String) async -> Outcome,
        report: (Sample, Bool) async -> Void
    ) async {
        guard !Task.isCancelled else { return }
        await withTaskGroup(of: (Target, Outcome).self) { group in
            var pending = ArraySlice(targets)
            func schedule(_ target: Target) {
                group.addTask { (target, await measure(target.primary)) }
            }

            for _ in 0..<min(concurrency, pending.count) {
                if let target = pending.popFirst() { schedule(target) }
            }
            while let (target, result) = await group.next(), !Task.isCancelled {
                let retry = result == .noResponse ? target.fallback : nil
                if let retry { pending.append(Target(primary: retry, region: target.region)) }
                if let next = pending.popFirst() { schedule(next) }
                await report(Sample(server: target.primary, region: target.region, outcome: result), retry == nil)
            }
            group.cancelAll()
        }
    }
}
