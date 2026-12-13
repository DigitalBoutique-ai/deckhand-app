import Foundation

/// Crypto prices for `ticker` buttons (D19): CoinGecko's keyless simple-price API, fetched on the
/// Mac once an hour so phones never need internet access. Only coin ids go out; nothing about
/// the user does.
@MainActor
public final class CryptoService {
    public private(set) var current: JSON?
    weak var engine: Engine?
    private var timer: Timer?
    private var lastFetch: Date?
    private var lastFailed = false
    private var fetching = false

    /// CoinGecko id -> ticker symbol shown on the bar.
    static let symbols: [String: String] = ["bitcoin": "BTC", "ethereum": "ETH", "solana": "SOL"]
    static let defaultCoins = ["bitcoin", "ethereum"]

    init() {}

    /// Last good prices, kept on disk so a restart with no internet still has something to show.
    static var cacheFile: URL { Paths.supportDir.appendingPathComponent("crypto-cache.json") }

    func start() {
        if let d = try? Data(contentsOf: Self.cacheFile), let j = JSON.parse(d), j["coins"] != nil, case .object(var o) = j {
            o["stale"] = .bool(true)   // until the first fetch since launch succeeds
            current = .object(o)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maybeFetch() }
        }
    }

    private var coins: [String]? {
        let tickers = engine?.config.pages.flatMap { $0.buttons.filter { $0.action.type == "ticker" && ($0.action.source ?? "crypto") == "crypto" } } ?? []
        guard !tickers.isEmpty else { return nil }
        var seen = Set<String>(), out: [String] = []
        for b in tickers { for c in b.action.coins ?? Self.defaultCoins where seen.insert(c).inserted { out.append(c) } }
        return out
    }

    /// Hourly; a failure retries after 5 minutes and keeps the last good prices on screen.
    func maybeFetch(force: Bool = false) {
        guard let coins, !fetching else { return }
        let age = lastFetch.map { Date().timeIntervalSince($0) } ?? .infinity
        guard force || current == nil || age > (lastFailed ? 300 : 3600) else { return }   // a loaded cache has no lastFetch, so it fetches at once
        fetching = true
        Task {
            let data = await Self.fetch(coins)
            self.fetching = false
            self.lastFetch = Date()
            self.lastFailed = data["error"] != nil
            if self.lastFailed, let cur = self.current, cur["error"] == nil {
                // Keep the last good prices on screen, marked stale so the bar shows their time.
                guard cur["stale"] == nil, case .object(var o) = cur else { return }
                o["stale"] = .bool(true)
                self.current = .object(o)
                self.engine?.server.broadcast(["t": "crypto", "data": self.current!])
                return
            }
            if !self.lastFailed { try? data.data().write(to: Self.cacheFile, options: .atomic) }
            if data != self.current {
                self.current = data
                self.engine?.server.broadcast(["t": "crypto", "data": data])
            }
        }
    }

    static func fetch(_ coins: [String]) async -> JSON {
        var c = URLComponents(string: "https://api.coingecko.com/api/v3/simple/price")
        c?.queryItems = [
            .init(name: "ids", value: coins.joined(separator: ",")),
            .init(name: "vs_currencies", value: "usd"),
            .init(name: "include_24hr_change", value: "true"),
        ]
        guard let url = c?.url else { return ["error": "Prices unavailable"] }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Deckhand", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200, let j = JSON.parse(d) else {
                ActionLog.write(device: "Mac", ip: "", action: "crypto:fetch", result: "fail HTTP \(status)")
                return ["error": "Prices unavailable"]
            }
            return parse(j, coins: coins, now: Date())
        } catch {
            let e = error as NSError
            ActionLog.write(device: "Mac", ip: "", action: "crypto:fetch", result: "fail \(e.domain) \(e.code)")
            return ["error": "Prices unavailable"]
        }
    }

    /// `{"bitcoin":{"usd":97000.1,"usd_24h_change":1.23}, ...}` -> rows in the configured order.
    public static func parse(_ j: JSON, coins: [String], now: Date) -> JSON {
        var rows: [JSON] = []
        for id in coins {
            guard let usd = j[id]?["usd"]?.double else { continue }
            rows.append([
                "sym": .string(symbols[id] ?? id.uppercased()),
                "usd": .number(usd),
                "chg": .number(j[id]?["usd_24h_change"]?.double ?? 0),
            ])
        }
        if rows.isEmpty { return ["error": "Prices unavailable"] }
        return ["coins": .array(rows), "updated": .number(now.timeIntervalSince1970 * 1000)]
    }
}
