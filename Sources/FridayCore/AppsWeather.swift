import Foundation

/// Weather from Open-Meteo, which is free and needs no key.
public enum AppsWeather {
    struct Place: Equatable, Sendable { var name: String, latitude: Double, longitude: Double }

    static func searchURL(_ name: String) -> URL? {
        url("https://geocoding-api.open-meteo.com/v1/search", ["name": name, "count": "1", "language": "en", "format": "json"])
    }

    /// The best match. The service leaves "results" out when there isn't one.
    static func place(_ response: JSON) -> Place? {
        guard let first = response["results"].array?.first, let latitude = first["latitude"].double,
            let longitude = first["longitude"].double, let name = first["name"].string
        else { return nil }
        var parts = [name]
        for part in [first["admin1"].string, first["country"].string].compactMap({ $0 }) where !parts.contains(part) { parts.append(part) }
        return Place(name: parts.joined(separator: ", "), latitude: latitude, longitude: longitude)
    }

    static func forecastURL(_ place: Place, days: Int, fahrenheit: Bool) -> URL? {
        url(
            "https://api.open-meteo.com/v1/forecast",
            [
                "latitude": String(place.latitude), "longitude": String(place.longitude), "timezone": "auto",
                "forecast_days": String(days), "temperature_unit": fahrenheit ? "fahrenheit" : "celsius",
                "wind_speed_unit": fahrenheit ? "mph" : "kmh",
                "current": "temperature_2m,apparent_temperature,weather_code,wind_speed_10m",
                "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset",
            ])
    }

    /// Plain lines Claude can turn into speech. Missing numbers are left out.
    static func describe(_ response: JSON, place: Place) throws -> String {
        if let reason = response["reason"].string { throw AppsError("The weather service said: \(AppsText.gist(reason))") }
        func degrees(_ value: Double?) -> String? {
            value.map { "\(Int($0.rounded())) degrees" }
        }
        let current = response["current"], daily = response["daily"]
        var lines: [String] = []
        if let temperature = degrees(current["temperature_2m"].double) {
            var parts = [temperature]
            if let feels = degrees(current["apparent_temperature"].double), feels != temperature { parts.append("feels like \(feels)") }
            if let sky = current["weather_code"].int.map(sky) { parts.append(sky) }
            if let wind = current["wind_speed_10m"].double {
                parts.append("wind \(Int(wind.rounded())) \(response["current_units"]["wind_speed_10m"].string == "km/h" ? "kilometers" : "miles") an hour")
            }
            lines.append("Now in \(place.name): \(parts.joined(separator: ", ")).")
        }
        // The dates are already local to the place, so they're read and written in one fixed zone.
        let zone = TimeZone(secondsFromGMT: 0)!
        for (index, day) in (daily["time"].array ?? []).enumerated() {
            func value(_ key: String) -> JSON { daily[key].array.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? .null }
            guard let date = AppsDate(day.string, timeZone: zone) else { continue }
            var parts: [String] = []
            if let sky = value("weather_code").int.map(sky) { parts.append(sky) }
            if let high = degrees(value("temperature_2m_max").double) { parts.append("high \(high)") }
            if let low = degrees(value("temperature_2m_min").double) { parts.append("low \(low)") }
            if let chance = value("precipitation_probability_max").int { parts.append("\(chance) percent chance of rain or snow") }
            if index == 0, let up = AppsDate(value("sunrise").string, timeZone: zone), let down = AppsDate(value("sunset").string, timeZone: zone) {
                parts.append("sun up \(up.time(timeZone: zone)), down \(down.time(timeZone: zone))")
            }
            if !parts.isEmpty { lines.append("\(AppsDate.format(date.date, "EEEE d MMMM", zone)): \(parts.joined(separator: ", ")).") }
        }
        guard !lines.isEmpty else { throw AppsError("The weather service sent back something I couldn't read.") }
        if current == .null { lines.insert("In \(place.name):", at: 0) }
        return lines.joined(separator: "\n")
    }

    /// The World Meteorological Organization's codes, as listed in Open-Meteo's documentation.
    static func sky(_ code: Int) -> String {
        switch code {
        case 0: "clear"
        case 1: "mostly clear"
        case 2: "partly cloudy"
        case 3: "overcast"
        case 45, 48: "foggy"
        case 51, 53, 55: "drizzle"
        case 56, 57: "freezing drizzle"
        case 61: "light rain"
        case 63: "rain"
        case 65: "heavy rain"
        case 66, 67: "freezing rain"
        case 71: "light snow"
        case 73: "snow"
        case 75: "heavy snow"
        case 77: "snow grains"
        case 80, 81: "showers"
        case 82: "violent showers"
        case 85, 86: "snow showers"
        case 95: "thunderstorms"
        case 96, 99: "thunderstorms with hail"
        default: "unusual conditions"
        }
    }

    /// - Parameter fetch: Downloads a page. The service answers mistakes with JSON too, so pass that on.
    public static func tool(fahrenheit: Bool, fetch: @escaping @Sendable (URL) async throws -> Data) -> Tool {
        @Sendable func get(_ url: URL?) async throws -> JSON {
            guard let url else { throw AppsError("That place can't be looked up.") }
            let data: Data
            do { data = try await fetch(url) } catch {
                try Task.checkCancellation()
                throw AppsError("I couldn't reach the weather service. Check the internet connection.")
            }
            guard let json = JSON(data: data) else { throw AppsError("The weather service isn't working right now.") }
            return json
        }
        return Tool(
            "weather", "Current weather and a daily forecast for a named place, in \(fahrenheit ? "Fahrenheit" : "Celsius"). Better than searching the web. Ask where the user is if you don't know.",
            properties: [
                "place": .field("string", "A town or postal code. Add a state or country after a comma if it's a common name: Paris, Texas."),
                "days": .field("integer", "How many days, counting today, up to 16. Usually 1 to 3."),
            ], required: ["place"]
        ) { input in
            let name = input.text("place") ?? ""
            guard let place = place(try await get(searchURL(name))) else { return .error("I couldn't find a place called \(AppsText.gist(name, limit: 60)).") }
            let days = min(16, max(1, input["days"].int ?? 3))
            return .text(try describe(try await get(forecastURL(place, days: days, fahrenheit: fahrenheit)), place: place))
        }
    }

    private static func url(_ base: String, _ query: [String: String]) -> URL? {
        var parts = URLComponents(string: base)
        parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // A plus sign would otherwise be read as a space.
        let encoded = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = encoded
        return parts?.url
    }
}
