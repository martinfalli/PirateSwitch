import Foundation

/// Which country the Mac is in, from its time zone. With the time zone set
/// automatically (System Settings → General → Date & Time), macOS sets it
/// from the Mac's location, so this needs no location permission.
public struct CountryLookup {
    /// Time zone identifier → ISO 3166 country code.
    private var countries: [String: String] = [:]

    /// `zoneTab`: the contents of /usr/share/zoneinfo/zone.tab, whose lines
    /// read "DE <tab> +5230+01322 <tab> Europe/Berlin <tab> comment".
    public init(zoneTab: String) {
        for line in zoneTab.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 3 else { continue }
            countries[String(fields[2])] = String(fields[0])
        }
    }

    public func country(forTimeZone identifier: String) -> String? {
        countries[identifier]
    }

    /// Every country that has a time zone of its own.
    public var countryCodes: Set<String> {
        Set(countries.values)
    }

    /// "/var/db/timezone/zoneinfo/Europe/Sofia" → "Europe/Sofia", from where
    /// /etc/localtime points. Read directly rather than through TimeZone,
    /// which caches the system time zone.
    public static func timeZoneIdentifier(fromLocaltimeLink link: String) -> String? {
        guard let range = link.range(of: "zoneinfo/") else { return nil }
        let identifier = String(link[range.upperBound...])
        return identifier.isEmpty ? nil : identifier
    }

    /// Whether the kill switch applies in `country`. No countries chosen
    /// means everywhere, and an unknown country counts as one where it applies.
    public static func killSwitchApplies(in country: String?, activeCountries: Set<String>) -> Bool {
        guard !activeCountries.isEmpty, let country else { return true }
        return activeCountries.contains(country)
    }
}

/// Whether the country from the time zone can be trusted yet. After a trip the
/// time zone can still be the old country's for a while, so the country is on
/// hold after the Mac sleeps or this app starts, and on a network not seen
/// before. The hold ends when the time zone changes, after a minute, or as soon
/// as the Mac is on a network where that same country was confirmed before.
public struct CountryConfirmation {
    public static let holdDuration: UInt64 = 60_000_000_000

    /// Network → the country confirmed there. A network is identified by its
    /// router (see `update`).
    public private(set) var knownNetworks: [String: String]
    /// Until when the country is unconfirmed, on a clock that stops while the
    /// Mac sleeps; nil once confirmed.
    private var unconfirmedUntil: UInt64?
    private var timeZone: String?
    private var network: String?

    public init(knownNetworks: [String: String] = [:]) {
        self.knownNetworks = knownNetworks
    }

    public var confirmed: Bool { unconfirmedUntil == nil }

    /// The Mac is going to sleep, just woke up, or this app just started.
    public mutating func hold(now: UInt64) {
        unconfirmedUntil = now + Self.holdDuration
    }

    /// The user said where they are.
    public mutating func confirm() {
        unconfirmedUntil = nil
    }

    /// `network`: the network the Mac is on, by its router; nil if none, or
    /// one that travels along, like a hotspot. Returns true when
    /// `knownNetworks` changed.
    public mutating func update(timeZone: String, country: String?, network: String?, now: UInt64) -> Bool {
        let timeZoneChanged = self.timeZone.map { $0 != timeZone } ?? false
        let joinedNetwork = network != nil && network != self.network
        self.timeZone = timeZone
        self.network = network

        let known = network.flatMap { knownNetworks[$0] }
        if timeZoneChanged {
            // macOS just set it from where the Mac is.
            unconfirmedUntil = nil
        } else if joinedNetwork && known == nil {
            unconfirmedUntil = max(unconfirmedUntil ?? 0, now + Self.holdDuration)
        }
        if let country, known == country { unconfirmedUntil = nil }
        if let until = unconfirmedUntil, now >= until { unconfirmedUntil = nil }

        guard confirmed, let network, let country, known != country else { return false }
        knownNetworks[network] = country
        return true
    }
}
