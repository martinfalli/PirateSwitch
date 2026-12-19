import Testing
@testable import PirateSwitchCore

struct KillSwitchEngineTests {
    let vpn = VPNStatus(interface: "utun4", ipv4: "10.64.0.2")
    let vpnBinding = Binding(ipv4: "10.64.0.2", ipv6: Binding.blockedIPv6)

    private func snap(vpn: VPNStatus?, running: Bool, enabled: Bool = true, freeze: Bool = true,
                      metered: Bool = false, sleeping: Bool = false, confirming: Bool = false) -> Snapshot {
        Snapshot(enabled: enabled, vpn: vpn, transmissionRunning: running, freezeWhileDown: freeze,
                 meteredNetwork: metered, sleeping: sleeping, confirmingCountry: confirming)
    }

    /// Engine with Transmission already running and bound to `vpn`.
    private func boundEngine() -> KillSwitchEngine {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: false)
        _ = engine.update(snap(vpn: vpn, running: false))
        #expect(engine.update(snap(vpn: vpn, running: true)) == [])
        #expect(engine.isBound(to: vpn))
        return engine
    }

    @Test func bindsToVPNWhenConnected() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: false)
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.writeBinding(vpnBinding)])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [])
    }

    @Test func vpnDropFreezesAndReconnectResumesWithoutRestart() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: nil, running: true))
                == [.writeBinding(.blocked), .freezeTransmission, .notify(.frozen)])
        // Keep it frozen, notify once.
        #expect(engine.update(snap(vpn: nil, running: true)) == [.freezeTransmission])

        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.writeBinding(vpnBinding), .resumeTransmission, .notify(.resumed(ipv4: "10.64.0.2"))])
        #expect(engine.update(snap(vpn: vpn, running: true)) == [])
    }

    @Test func reconnectWithNewAddressRestartsCleanly() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: nil, running: true))

        let newVPN = VPNStatus(interface: "utun5", ipv4: "10.64.0.9")
        #expect(engine.update(snap(vpn: newVPN, running: true))
                == [.writeBinding(.vpn(newVPN)), .notify(.rebinding(ipv4: "10.64.0.9")),
                    .resumeTransmission, .quitTransmission(force: false)])
        #expect(engine.update(snap(vpn: newVPN, running: true)) == [])
        #expect(engine.update(snap(vpn: newVPN, running: false)) == [.launchTransmission])
        #expect(engine.update(snap(vpn: newVPN, running: true)) == [])
        #expect(engine.isBound(to: newVPN))
    }

    @Test func openedWithoutVPNIsFrozenThenRestartedWhenVPNConnects() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: false)
        #expect(engine.update(snap(vpn: nil, running: false)) == [.writeBinding(.blocked)])
        #expect(engine.update(snap(vpn: nil, running: true)) == [.freezeTransmission, .notify(.frozen)])
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.writeBinding(vpnBinding), .notify(.rebinding(ipv4: "10.64.0.2")), .quitTransmission(force: true)])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.launchTransmission])
    }

    @Test func unboundTransmissionIsKilledAndRestartedOnStartup() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.writeBinding(vpnBinding), .notify(.rebinding(ipv4: "10.64.0.2")), .quitTransmission(force: true)])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.launchTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true)) == [])
        #expect(engine.isBound(to: vpn))
    }

    @Test func unboundTransmissionWithoutVPNIsFrozenImmediately() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: nil, running: true))
                == [.writeBinding(.blocked), .freezeTransmission, .notify(.frozen)])
    }

    @Test func startupResumesTransmissionLeftFrozen() {
        let engine = KillSwitchEngine(storedBinding: vpnBinding, transmissionRunning: true)
        #expect(engine.update(snap(vpn: vpn, running: true)) == [.resumeTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true)) == [])
    }

    @Test func withoutFreezingBoundTransmissionKeepsRunning() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: nil, running: true, freeze: false)) == [.writeBinding(.blocked)])
        #expect(engine.update(snap(vpn: vpn, running: true, freeze: false)) == [.writeBinding(vpnBinding)])
    }

    @Test func withoutFreezingUnboundTransmissionIsKilled() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: nil, running: true, freeze: false))
                == [.writeBinding(.blocked), .quitTransmission(force: true)])
    }

    @Test func disablingResumesAndRestartsTransmissionWithoutBinding() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: nil, running: true))
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false))
                == [.resumeTransmission, .writeBinding(.unrestricted), .notify(.unbinding), .quitTransmission(force: false)])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false)) == [])
        #expect(engine.update(snap(vpn: nil, running: false, enabled: false)) == [.launchTransmission])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false)) == [])
        #expect(engine.runningBinding == .unrestricted)
    }

    @Test func disablingLeavesUnboundTransmissionRunning() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: false)
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false)) == [])
    }

    @Test func disablingFinishesPendingRestart() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: vpn, running: true))
        // It was quit to be rebound; reopen it rather than leave it closed.
        #expect(engine.update(snap(vpn: vpn, running: false, enabled: false))
                == [.writeBinding(.unrestricted), .launchTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true, enabled: false)) == [])
    }

    @Test func quittingResumesBoundTransmission() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: nil, running: true))
        #expect(engine.terminate(poweringOff: false) == [.resumeTransmission])
    }

    @Test func quittingKillsUnboundTransmissionInsteadOfResumingIt() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: nil, running: true))
        #expect(engine.frozen)
        #expect(engine.terminate(poweringOff: false) == [.quitTransmission(force: true)])
    }

    @Test func poweringOffKillsFrozenTransmission() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: nil, running: true))
        #expect(engine.terminate(poweringOff: true) == [.quitTransmission(force: true)])
    }

    @Test func quittingLeavesRunningTransmissionAlone() {
        let engine = boundEngine()
        #expect(engine.terminate(poweringOff: false) == [])
        #expect(engine.terminate(poweringOff: true) == [])
    }

    @Test func sleepFreezesQuietlyAndWakingResumes() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: vpn, running: true, sleeping: true)) == [.freezeTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true, sleeping: true)) == [.freezeTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true)) == [.resumeTransmission])
    }

    @Test func wakingWithoutVPNKeepsItFrozen() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: vpn, running: true, sleeping: true))
        #expect(engine.update(snap(vpn: nil, running: true))
                == [.writeBinding(.blocked), .freezeTransmission, .notify(.frozen)])
    }

    @Test func sleepWithoutFreezingLeavesItRunning() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: vpn, running: true, freeze: false, sleeping: true)) == [])
    }

    @Test func meteredNetworkFreezesAndLeavingItResumes() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: vpn, running: true, metered: true))
                == [.freezeTransmission, .notify(.frozenOnMeteredNetwork)])
        #expect(engine.update(snap(vpn: vpn, running: true, metered: true)) == [.freezeTransmission])
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.resumeTransmission, .notify(.resumedOffMeteredNetwork)])
    }

    @Test func meteredNetworkPostponesRestart() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: vpn, running: true, metered: true))
                == [.writeBinding(vpnBinding), .freezeTransmission, .notify(.frozenOnMeteredNetwork)])
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.notify(.rebinding(ipv4: "10.64.0.2")), .quitTransmission(force: true)])
    }

    @Test func meteredNetworkFreezesWithKillSwitchOff() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false)) == [.resumeTransmission])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false, metered: true))
                == [.freezeTransmission, .notify(.frozenOnMeteredNetwork)])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false, metered: true)) == [.freezeTransmission])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false))
                == [.resumeTransmission, .notify(.resumedOffMeteredNetwork)])
    }

    @Test func meteredNetworkPostponesRestartWithoutBinding() {
        let engine = boundEngine()
        #expect(engine.update(snap(vpn: vpn, running: true, enabled: false, metered: true))
                == [.writeBinding(.unrestricted), .freezeTransmission, .notify(.frozenOnMeteredNetwork)])
        // Off the hotspot it's restarted, which says enough.
        #expect(engine.update(snap(vpn: vpn, running: true, enabled: false))
                == [.resumeTransmission, .notify(.unbinding), .quitTransmission(force: false)])
        #expect(engine.update(snap(vpn: vpn, running: false, enabled: false, metered: true)) == [])
        #expect(engine.update(snap(vpn: vpn, running: false, enabled: false)) == [.launchTransmission])
    }

    @Test func quittingResumesHotspotFreezeWithKillSwitchOff() {
        // Nothing needs keeping off the internet, so it isn't killed.
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: nil, running: true, enabled: false, metered: true))
        #expect(engine.terminate(poweringOff: false) == [.resumeTransmission])
        _ = engine.update(snap(vpn: nil, running: true, enabled: false, metered: true))
        #expect(engine.terminate(poweringOff: true) == [.resumeTransmission])
    }

    @Test func relaunchWaitsUntilItWouldNotBeFrozen() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: vpn, running: true))
        #expect(engine.update(snap(vpn: vpn, running: false, sleeping: true)) == [])
        #expect(engine.update(snap(vpn: vpn, running: false, metered: true)) == [])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.launchTransmission])
    }

    @Test func quitFromTheMenuAsksTransmissionToQuit() {
        let engine = boundEngine()
        #expect(engine.quitRequested() == [.askTransmissionToQuit])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [])
    }

    @Test func quitFromTheMenuKillsFrozenTransmission() {
        let engine = boundEngine()
        _ = engine.update(snap(vpn: nil, running: true))
        #expect(engine.quitRequested() == [.quitTransmission(force: true)])
        // Not quit again while it's on its way out, nor reopened.
        #expect(engine.update(snap(vpn: nil, running: true)) == [.freezeTransmission])
        #expect(engine.update(snap(vpn: nil, running: false)) == [])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.writeBinding(vpnBinding)])
    }

    @Test func quitFromTheMenuCancelsRestart() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.writeBinding(vpnBinding), .notify(.rebinding(ipv4: "10.64.0.2")), .quitTransmission(force: true)])
        // Assumed frozen at startup, and already being killed.
        #expect(engine.quitRequested() == [.quitTransmission(force: true)])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [])
    }

    @Test func confirmingCountryFreezesQuietlyThenPausedCountryResumes() {
        // Running unbound, as it does where the kill switch is paused.
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: nil, running: true, enabled: false))
        // Even with freezing off, and no notification.
        #expect(engine.update(snap(vpn: nil, running: true, freeze: false, confirming: true))
                == [.writeBinding(.blocked), .freezeTransmission])
        // Still the paused country: resumed, no restart.
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false, freeze: false))
                == [.resumeTransmission, .writeBinding(.unrestricted)])
        #expect(engine.update(snap(vpn: nil, running: true, enabled: false, freeze: false)) == [])
    }

    @Test func confirmingCountryWaitsThenActiveCountryRebinds() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: vpn, running: true, enabled: false))
        // Not restarted while the country is unconfirmed.
        #expect(engine.update(snap(vpn: vpn, running: true, confirming: true))
                == [.writeBinding(vpnBinding), .freezeTransmission])
        // Arrived where the kill switch is on: unbound, so killed and reopened bound.
        #expect(engine.update(snap(vpn: vpn, running: true))
                == [.notify(.rebinding(ipv4: "10.64.0.2")), .quitTransmission(force: true)])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.launchTransmission])
    }

    @Test func relaunchWaitsWhileConfirmingCountry() {
        let engine = KillSwitchEngine(storedBinding: .unrestricted, transmissionRunning: true)
        _ = engine.update(snap(vpn: vpn, running: true))
        #expect(engine.update(snap(vpn: vpn, running: false, confirming: true)) == [])
        #expect(engine.update(snap(vpn: vpn, running: false)) == [.launchTransmission])
    }

    @Test func ipv6IsAlwaysBlocked() {
        #expect(Binding.vpn(vpn).ipv6 == Binding.blockedIPv6)
        #expect(Binding.vpn(vpn).isRestricted)
        #expect(!Binding.unrestricted.isRestricted)
    }
}
