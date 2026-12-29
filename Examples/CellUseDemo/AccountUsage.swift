import Foundation

struct AccountUsage: Decodable {
    struct Limits: Decodable {
        let primary_window: Window?
        let secondary_window: Window?
        var limit_reached: Bool?
        var allowed: Bool?
    }
    struct Window: Decodable {
        let used_percent: Double
        let limit_window_seconds: Int
        let reset_at: Int

        var label: String {
            let seconds = limit_window_seconds
            if seconds == 604800 { return String(localized:"Weekly") }
            if seconds % 3600 == 0 { return String(localized:"\(seconds/3600) hour") }
            return String(localized:"\(seconds/60) min")
        }
        var remaining: String { (1-used_percent/100).formatted(.percent.precision(.fractionLength(0...2))) }
    }
    private let limits: Limits
    /// Skydive has limits of its own on this account. Otherwise these are the shared ones.
    let separate: Bool
    var reached: Bool { limits.limit_reached == true || limits.allowed == false }

    private enum Keys: String, CodingKey { case skydive_rate_limit, rate_limit }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy:Keys.self)
        // Never show the shared limits in place of Skydive's own that can't be read.
        let own = try box.decodeIfPresent(Limits.self,forKey:.skydive_rate_limit)
        separate = own != nil
        limits = try own ?? box.decode(Limits.self,forKey:.rate_limit)
    }
    var windows: [Window] {
        [limits.primary_window,limits.secondary_window].compactMap { $0 }.filter {
            (0...100).contains($0.used_percent) && $0.limit_window_seconds > 0 && $0.reset_at > 0
        }
    }

    struct Change: Codable, Sendable {
        let seconds: Int
        let points: Double
    }
    func changes(since before: AccountUsage) -> [Change] {
        guard separate == before.separate else { return [] }
        return windows.compactMap { current in
            guard let start = before.windows.first(where:{
                $0.limit_window_seconds == current.limit_window_seconds && $0.reset_at == current.reset_at
            }), current.used_percent >= start.used_percent else { return nil }
            return Change(seconds:current.limit_window_seconds,points:current.used_percent-start.used_percent)
        }
    }
}
