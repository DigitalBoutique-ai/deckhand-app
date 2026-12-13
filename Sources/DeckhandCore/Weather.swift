import Foundation

/// Open-Meteo (no API key). Fetched on the Mac so tablets never need internet access.
@MainActor
public final class WeatherService {
    public private(set) var current: JSON?
    weak var engine: Engine?
    private var lastFetch: Date?
    private var lastKey: String?
    private var timer: Timer?
    private var fetching = false
    /// The last fetch failed; retry after a minute instead of 15.
    private var lastFailed = false
    private var goodKey: String?

    init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maybeFetch() }
        }
    }

    /// Refresh every 15 minutes while someone is connected, or when the location changes.
    func maybeFetch(force: Bool = false) {
        guard let e = engine, let w = e.config.weather else { return }
        guard e.config.pages.contains(where: { $0.buttons.contains { $0.action.type == "weather" } }) else { return }
        let key = "\(w.latitude),\(w.longitude),\(w.units ?? "")"
        // A failed fetch (offline at launch, DNS not up yet) retries after a minute, not 15.
        let stale = lastFetch.map { Date().timeIntervalSince($0) > (lastFailed ? 60 : 15 * 60) } ?? true
        guard force || key != lastKey || (stale && e.clientCount > 0) else { return }
        guard !fetching else { return }
        fetching = true
        lastKey = key
        Task {
            let data = await Self.fetch(w)
            self.fetching = false
            self.lastFetch = Date()
            guard let data else { return }
            let failed = data["error"] != nil
            self.lastFailed = failed
            // Keep showing the last good forecast through a failed refresh (same location only).
            if failed, let cur = self.current, cur["error"] == nil, key == self.goodKey { return }
            if !failed { self.goodKey = key }
            self.current = data
            e.server.broadcast(["t": "weather", "data": data])
        }
    }

    static func url(_ w: WeatherConfig) -> URL? {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        c?.queryItems = [
            .init(name: "latitude", value: String(w.latitude)),
            .init(name: "longitude", value: String(w.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "hourly", value: "precipitation_probability"),
            .init(name: "forecast_days", value: "2"),
            .init(name: "timezone", value: "auto"),
            .init(name: "temperature_unit", value: (w.units ?? "fahrenheit") == "celsius" ? "celsius" : "fahrenheit"),
        ]
        return c?.url
    }

    static func fetch(_ w: WeatherConfig) async -> JSON? {
        guard let u = url(w) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 15)
        req.setValue("Deckhand", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200, let j = JSON.parse(d) else {
                ActionLog.write(device: "Mac", ip: "", action: "weather:fetch", result: "fail HTTP \(status), \(d.count) bytes")
                return ["error": "Weather unavailable"]
            }
            return parse(j)
        } catch {
            // Domain and code only: the full description can include the URL (the coordinates).
            let e = error as NSError
            ActionLog.write(device: "Mac", ip: "", action: "weather:fetch", result: "fail \(e.domain) \(e.code)")
            return ["error": "Weather unavailable"]
        }
    }

    /// Reduce the Open-Meteo response to what the tile shows.
    public static func parse(_ j: JSON) -> JSON {
        let cur = j["current"]
        let code = cur?["weather_code"]?.int ?? 0
        let isDay = (cur?["is_day"]?.int ?? 1) == 1
        let (cond, icon) = describe(code, isDay: isDay)
        let high = j["daily"]?["temperature_2m_max"]?.array?.first?.double ?? 0
        let low = j["daily"]?["temperature_2m_min"]?.array?.first?.double ?? 0
        // Next 12 hours of precipitation probability, starting at the current hour.
        var rain: [JSON] = []
        if let times = j["hourly"]?["time"]?.array?.compactMap(\.string),
           let probs = j["hourly"]?["precipitation_probability"]?.array,
           let now = cur?["time"]?.string {
            let hour = String(now.prefix(13))
            let start = times.firstIndex { $0.hasPrefix(hour) } ?? 0
            for i in start..<min(start + 12, probs.count) { rain.append(.number(probs[i].double ?? 0)) }
        }
        return [
            "temp": .number(cur?["temperature_2m"]?.double ?? 0),
            "high": .number(high), "low": .number(low),
            "condition": .string(cond), "icon": .string(icon),
            "rain": .array(rain),
        ]
    }

    public static func describe(_ code: Int, isDay: Bool) -> (String, String) {
        switch code {
        case 0: return ("Clear", isDay ? "sun" : "moon")
        case 1: return ("Mostly clear", isDay ? "sun" : "moon")
        case 2: return ("Partly cloudy", "cloud")
        case 3: return ("Overcast", "cloud")
        case 45, 48: return ("Fog", "fog")
        case 51, 53, 55, 56, 57: return ("Drizzle", "rain")
        case 61, 63, 65, 66, 67: return ("Rain", "rain")
        case 71, 73, 75, 77: return ("Snow", "snow")
        case 80, 81, 82: return ("Showers", "rain")
        case 85, 86: return ("Snow showers", "snow")
        case 95, 96, 99: return ("Thunderstorm", "storm")
        default: return ("—", "cloud")
        }
    }
}
