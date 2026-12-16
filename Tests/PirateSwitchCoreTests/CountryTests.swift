import Testing
@testable import PirateSwitchCore

struct CountryTests {
    let lookup = CountryLookup(zoneTab: """
        # tz zone descriptions
        BG\t+4241+02319\tEurope/Sofia
        DE\t+5230+01322\tEurope/Berlin\tmost of Germany
        DE\t+4742+00841\tEurope/Busingen\tBusingen
        """)

    @Test func timeZonesMapToCountries() {
        #expect(lookup.country(forTimeZone: "Europe/Berlin") == "DE")
        #expect(lookup.country(forTimeZone: "Europe/Busingen") == "DE")
        #expect(lookup.country(forTimeZone: "Europe/Sofia") == "BG")
        #expect(lookup.country(forTimeZone: "UTC") == nil)
        #expect(lookup.countryCodes == ["BG", "DE"])
    }

    @Test func timeZoneFromLocaltimeLink() {
        #expect(CountryLookup.timeZoneIdentifier(fromLocaltimeLink: "/var/db/timezone/zoneinfo/Europe/Sofia")
                == "Europe/Sofia")
        #expect(CountryLookup.timeZoneIdentifier(fromLocaltimeLink: "/usr/share/zoneinfo/America/Argentina/Salta")
                == "America/Argentina/Salta")
        #expect(CountryLookup.timeZoneIdentifier(fromLocaltimeLink: "/etc/somewhere") == nil)
    }

    @Test func killSwitchAppliesOnlyInChosenCountries() {
        #expect(CountryLookup.killSwitchApplies(in: "BG", activeCountries: []))
        #expect(CountryLookup.killSwitchApplies(in: "DE", activeCountries: ["DE"]))
        #expect(!CountryLookup.killSwitchApplies(in: "BG", activeCountries: ["DE"]))
        // Unknown counts as somewhere it applies.
        #expect(CountryLookup.killSwitchApplies(in: nil, activeCountries: ["DE"]))
    }
}
