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
