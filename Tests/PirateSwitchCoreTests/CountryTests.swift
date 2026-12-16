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

struct CountryConfirmationTests {
    let minute = CountryConfirmation.holdDuration
    let home = "IPv4.Router=192.168.68.1;IPv4.RouterHardwareAddress=aa"
    let cafe = "IPv4.Router=10.0.0.1;IPv4.RouterHardwareAddress=bb"

    @Test func holdEndsAfterAMinuteAndRemembersTheNetwork() {
        var confirmation = CountryConfirmation()
        confirmation.hold(now: 0)
        #expect(confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: 1) == false)
        #expect(!confirmation.confirmed)
        // A minute after joining the network, not after the hold started.
        #expect(confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: minute) == false)
        #expect(confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: minute + 1) == true)
        #expect(confirmation.confirmed)
        #expect(confirmation.knownNetworks == [home: "BG"])
    }

    @Test func knownNetworkEndsTheHoldRightAway() {
        var confirmation = CountryConfirmation(knownNetworks: [home: "BG"])
        confirmation.hold(now: 0)
        // Just woke up: not on any network yet.
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: nil, now: 1)
        #expect(!confirmation.confirmed)
        // Back on the home Wi-Fi.
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: 2)
        #expect(confirmation.confirmed)
    }

    @Test func knownNetworkInAnotherCountryDoesNotConfirm() {
        // The router was seen in Germany, but the time zone still says Bulgaria.
        var confirmation = CountryConfirmation(knownNetworks: [home: "DE"])
        confirmation.hold(now: 0)
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: 1)
        #expect(!confirmation.confirmed)
    }

    @Test func newNetworkStartsAHold() {
        var confirmation = CountryConfirmation(knownNetworks: [home: "BG"])
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: 0)
        #expect(confirmation.confirmed)
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: cafe, now: 10)
        #expect(!confirmation.confirmed)
        // Leaving the network doesn't, and coming back home ends it.
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: nil, now: 11)
        #expect(!confirmation.confirmed)
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: home, now: 12)
        #expect(confirmation.confirmed)
    }

    @Test func timeZoneChangeConfirmsRightAway() {
        var confirmation = CountryConfirmation()
        _ = confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: nil, now: 0)
        confirmation.hold(now: 1)
        _ = confirmation.update(timeZone: "Europe/Berlin", country: "DE", network: cafe, now: 2)
        #expect(confirmation.confirmed)
        #expect(confirmation.knownNetworks == [cafe: "DE"])
    }

    @Test func noNetworkIsRemembered() {
        var confirmation = CountryConfirmation()
        #expect(confirmation.update(timeZone: "Europe/Sofia", country: "BG", network: nil, now: 0) == false)
        #expect(confirmation.knownNetworks.isEmpty)
    }

    @Test func confirmEndsTheHold() {
        var confirmation = CountryConfirmation()
        confirmation.hold(now: 0)
        confirmation.confirm()
        #expect(confirmation.confirmed)
    }
}
