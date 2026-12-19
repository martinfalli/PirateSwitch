import AppKit
import Network
import ServiceManagement
import PirateSwitchCore

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private let settings = Settings()
    private let keepAwake = KeepAwake()
    private let eventLog = EventLog()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let pathMonitor = NWPathMonitor()
    private var physicalPathMonitor: NWPathMonitor?
    private var engine: KillSwitchEngine!
    private var timer: Timer?
    private var appsObservation: NSKeyValueObservation?

    private var interfaces: [NetworkInterface] = []
    private var vpn: VPNStatus?
    private var poweringOff = false
    /// When the Mac said it's going to sleep, on a clock that stops while it sleeps.
    private var sleptAt: UInt64?
    private var pathIsMetered = false
    private var physicalPathIsMetered = false
    /// Whether the network macOS reports is where the Mac is now. Not from
    /// sleep until it reconnects after waking: until then it can still be the
    /// network from before, though the Mac may be somewhere else.
    private var networkIsCurrent = true
    private var bindingCheck: BindingCheck?
    /// Connections outside the VPN already notified about, while Transmission runs.
    private var reportedOutsideVPN: Set<String> = []

    private let countryLookup = CountryLookup(
        zoneTab: (try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)) ?? "")
    /// Where the Mac is, from its time zone; nil if unknown.
    private var country: String?
    /// Whether the time zone might still be from before a trip.
    private lazy var countryConfirmation = CountryConfirmation(knownNetworks: settings.knownNetworks)
    /// Whether the kill switch applies where the Mac is, by country alone.
    private var countryApplies: Bool?
    /// The kill switch is on and applies here, or might (country unconfirmed).
    private var protecting = true

    private var iconCache: [String: NSImage] = [:]

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = KillSwitchEngine(storedBinding: TransmissionPreferences.read(),
                                  transmissionRunning: Transmission.isRunning)
        Notifier.requestAuthorization()
        enableLaunchAtLoginOnFirstRun()
        eventLog.add("PirateSwitch started")
        holdUntilCountryConfirmed()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        // React instantly to network changes and to apps starting. The running
        // apps list changes as soon as a process registers, before it has
        // finished launching, so Transmission is caught early.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive || path.isConstrained
            let connected = path.status == .satisfied
            DispatchQueue.main.async {
                self?.pathIsMetered = metered
                self?.networkChanged(connected: connected)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "PirateSwitch.path"))
        // Some VPNs hide that the network underneath is a hotspot, so also
        // watch the path that leaves out tunnels.
        if #available(macOS 14, *) {
            let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.other])
            monitor.pathUpdateHandler = { [weak self] path in
                let metered = path.isExpensive || path.isConstrained
                let connected = path.status == .satisfied
                DispatchQueue.main.async {
                    self?.physicalPathIsMetered = metered
                    self?.networkChanged(connected: connected)
                }
            }
            monitor.start(queue: DispatchQueue(label: "PirateSwitch.physicalPath"))
            physicalPathMonitor = monitor
        }
        appsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(willPowerOff(_:)),
                              name: NSWorkspace.willPowerOffNotification, object: nil)

        // ...and poll every second as a safety net.
        let timer = Timer(timeInterval: 1, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        eventLog.add("PirateSwitch quit")
        // Don't leave Transmission frozen with nobody to resume it.
        if !poweringOff { perform(engine.terminate(poweringOff: false)) }
    }

    @objc private func willPowerOff(_ notification: Notification) {
        poweringOff = true
        perform(engine.terminate(poweringOff: true))
    }

    private func networkChanged(connected: Bool) {
        if connected && sleptAt == nil { networkIsCurrent = true }
        refresh()
    }

    @objc private func willSleep(_ notification: Notification) {
        sleptAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        networkIsCurrent = false
        eventLog.add("Mac went to sleep")
        holdUntilCountryConfirmed()
        refresh()
    }

    @objc private func didWake(_ notification: Notification) {
        sleptAt = nil
        eventLog.add("Mac woke up")
        holdUntilCountryConfirmed()
        refresh()
    }

    /// The Mac may have travelled: its time zone can still be the old country's
    /// for a while. Only matters where the kill switch is paused by country.
    private func holdUntilCountryConfirmed() {
        countryConfirmation.hold(now: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    /// Reads the time zone each time: TimeZone caches it.
    private func updateCountry() {
        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")
        let current = link.flatMap(CountryLookup.timeZoneIdentifier(fromLocaltimeLink:)) ?? TimeZone.current.identifier
        country = countryLookup.country(forTimeZone: current)
        // A hotspot goes wherever you go, so it says nothing about the country.
        let network = networkIsCurrent && !onMeteredNetwork ? SystemNetwork.networkSignature() : nil
        if countryConfirmation.update(timeZone: current, country: country, network: network,
                                      now: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) {
            settings.knownNetworks = countryConfirmation.knownNetworks
        }
        // Woke up without reconnecting: the minute is up, so go by it again.
        if countryConfirmation.confirmed && sleptAt == nil { networkIsCurrent = true }

        let applies = CountryLookup.killSwitchApplies(in: country, activeCountries: settings.activeCountries)
        if let countryApplies, applies != countryApplies, settings.enabled {
            let (title, body) = applies
                ? ("In \(countryName): kill switch on", "Transmission only uses the VPN again.")
                : ("In \(countryName): kill switch paused", "Transmission uses your normal connection here.")
            Notifier.post(title: title, body: body)
            eventLog.add(title)
        }
        countryApplies = applies
    }

    private var countryName: String {
        country.flatMap { Locale.current.localizedString(forRegionCode: $0) } ?? "this country"
    }

    @objc private func tick(_ sender: Any?) {
        refresh()
    }

    private var onMeteredNetwork: Bool { pathIsMetered || physicalPathIsMetered }

    private func refresh() {
        // That clock stops during sleep. If it ran on for a minute, the sleep
        // never happened, so don't wait for a wake that won't come.
        if let sleptAt, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - sleptAt > 60_000_000_000 {
            self.sleptAt = nil
        }

        interfaces = SystemNetwork.interfaces()
        let previousVPN = vpn
        vpn = VPNDetector.detect(interfaces: interfaces,
                                 routeSourceIPv4: SystemNetwork.routeSourceIPv4(),
                                 selection: settings.vpnSelection)
        if vpn != previousVPN {
            eventLog.add(vpn.map { "VPN connected (\($0.interface), \($0.ipv4))" } ?? "VPN disconnected")
        }

        updateCountry()
        let confirmingCountry = countryApplies == false && !countryConfirmation.confirmed
        protecting = settings.enabled && (countryApplies != false || confirmingCountry)

        let transmissionRunning = Transmission.isRunning
        let snapshot = Snapshot(enabled: protecting,
                                vpn: vpn,
                                transmissionRunning: transmissionRunning,
                                freezeWhileDown: settings.freezeWhileDown,
                                meteredNetwork: settings.freezeOnMeteredNetwork && onMeteredNetwork,
                                sleeping: sleptAt != nil,
                                confirmingCountry: confirmingCountry)
        perform(engine.update(snapshot))
        checkBinding(transmissionRunning: transmissionRunning)
        // So downloads keep going while you're away from the Mac. With the
        // kill switch on, Transmission can only download over the VPN.
        keepAwake.isOn = settings.keepAwake && transmissionRunning && !engine.frozen
            && (vpn != nil || !protecting)
        updateIcon()
    }

    private func perform(_ actions: [Action]) {
        for action in actions {
            switch action {
            case .writeBinding(let binding): TransmissionPreferences.write(binding)
            case .freezeTransmission: Transmission.freeze()
            case .resumeTransmission: Transmission.resume()
            case .quitTransmission(let force): Transmission.quit(force: force)
            case .askTransmissionToQuit: Transmission.askToQuit()
            case .launchTransmission: Transmission.launch()
            case .notify(let event):
                Notifier.post(event)
                eventLog.add(Notifier.text(for: event).title)
            }
        }
    }

    /// Confirms from Transmission's open sockets that it really only uses the
    /// VPN, and warns about any connection that doesn't.
    private func checkBinding(transmissionRunning: Bool) {
        if !transmissionRunning { reportedOutsideVPN = [] }
        guard protecting, let vpn, engine.isBound(to: vpn) else {
            bindingCheck = nil
            return
        }
        let sockets = Transmission.processIdentifiers.flatMap(SystemNetwork.sockets(pid:))
        let check = BindingCheck(sockets: sockets, vpnIPv4: vpn.ipv4)
        bindingCheck = check

        // Once per destination, not for every new local port.
        let new = check.outsideVPN.filter { socket in
            let key = "\(socket.kind) \(socket.remoteAddress ?? socket.localAddress):\(socket.remoteAddress == nil ? socket.localPort : socket.remotePort)"
            return reportedOutsideVPN.insert(key).inserted
        }
        guard let first = new.first else { return }
        for socket in new {
            let source = socket.source.map { " (\($0.name.lowercased()))" } ?? ""
            eventLog.add("Connection outside the VPN: \(socket.description)\(source)")
        }
        Notifier.postOutsideVPN(first, count: new.count)
    }

    // MARK: - Status item

    /// Pirate flag artwork bundled as PDFs; SF Symbols when run unbundled (`swift run`).
    private func menuBarIcon(_ style: MenuBarIconStyle, slashed: Bool) -> NSImage? {
        let name = (style == .flagOnly ? "MenuBarFlagOnly" : "MenuBarFlag") + (slashed ? "Slash" : "")
        if let icon = iconCache[name] { return icon }
        let image = Bundle.main.image(forResource: name)
        image?.size = NSSize(width: 18, height: 18)
        let icon = image ?? NSImage(systemSymbolName: slashed ? "flag.slash.fill" : "flag.fill",
                                    accessibilityDescription: nil)
        icon?.isTemplate = true
        iconCache[name] = icon
        return icon
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let description: String
        if !settings.enabled {
            description = "Kill switch off"
        } else if !protecting {
            description = "Kill switch paused in \(countryName)"
        } else if vpn != nil {
            description = bindingCheck?.outsideVPN.isEmpty == false
                ? "VPN connected, but Transmission has connections outside it" : "VPN connected"
        } else {
            description = "VPN down, Transmission cut off"
        }
        // Only when it changes: this runs every second, and setting a tooltip
        // re-creates its tracking area. Doing that while it's showing can leave
        // the tooltip stuck to the cursor.
        let toolTip = "PirateSwitch: \(description)"
        if button.toolTip != toolTip { button.toolTip = toolTip }
        if button.accessibilityLabel() != description { button.setAccessibilityLabel(description) }

        // Flag while protected, struck through while the VPN is down, greyed out when off or paused.
        let image = menuBarIcon(settings.menuBarIcon, slashed: protecting && vpn == nil)
        if button.image !== image { button.image = image }
        if image == nil { button.title = "☠︎" }
        if button.appearsDisabled == protecting {
            button.appearsDisabled = !protecting
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()

        menu.addItem(label(vpnStatusText))
        menu.addItem(label(transmissionStatusText))
        addOutsideVPNRows(to: menu)
        menu.addItem(.separator())

        menu.addItem(item("Kill Switch", #selector(toggleEnabled), checked: settings.enabled))
        menu.addItem(countriesMenu())
        menu.addItem(item("Freeze Transmission While VPN Is Down", #selector(toggleFreeze),
                          checked: settings.freezeWhileDown))
        menu.addItem(item("Freeze Transmission on Hotspot or Low Data Mode", #selector(toggleFreezeOnMeteredNetwork),
                          checked: settings.freezeOnMeteredNetwork))
        menu.addItem(item("Keep Mac Awake While Downloading", #selector(toggleKeepAwake),
                          checked: settings.keepAwake))
        menu.addItem(interfaceMenu())
        menu.addItem(iconStyleMenu())
        menu.addItem(.separator())

        menu.addItem(eventsMenu())
        let open = item("Open Transmission", #selector(openTransmission))
        open.isEnabled = Transmission.isInstalled
        menu.addItem(open)
        let quitTransmission = item("Quit Transmission", #selector(quitTransmission))
        quitTransmission.isEnabled = Transmission.isRunning
        menu.addItem(quitTransmission)
        menu.addItem(item("Launch at Login", #selector(toggleLaunchAtLogin),
                          checked: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        menu.addItem(item("Quit PirateSwitch", #selector(quit), key: "q"))
    }

    /// Each connection outside the VPN, grouped under what it is and how to
    /// turn it off when it's one Transmission makes on its own.
    private func addOutsideVPNRows(to menu: NSMenu) {
        let shown = Array(bindingCheck?.outsideVPN.prefix(5) ?? [])
        var sources: [SocketInfo.Source?] = []
        for socket in shown where !sources.contains(socket.source) { sources.append(socket.source) }

        for source in sources {
            let indent = source == nil ? 1 : 2
            if let source { menu.addItem(label(source.name, indent: 1)) }
            for socket in shown where socket.source == source {
                menu.addItem(label(socket.description, indent: indent))
            }
            if let source { menu.addItem(label(source.fix, indent: 2)) }
        }
    }

    private var vpnStatusText: String {
        guard let vpn else { return "VPN: not connected" }
        return "VPN: connected (\(vpn.interface), \(vpn.ipv4))"
    }

    private var transmissionStatusText: String {
        guard Transmission.isInstalled else { return "Transmission: not installed" }
        guard Transmission.isRunning else { return "Transmission: not running" }
        guard protecting else {
            if engine.frozen && settings.freezeOnMeteredNetwork && onMeteredNetwork {
                return "Transmission: frozen on a hotspot or Low Data Mode network"
            }
            guard engine.runningBinding == .unrestricted else { return "Transmission: restarting without the VPN binding…" }
            return settings.enabled ? "Transmission: normal internet, kill switch paused in \(countryName)"
                                    : "Transmission: running, kill switch off"
        }
        if countryApplies == false {
            return "Transmission: frozen for up to a minute, in case you've left \(countryName)"
        }
        if engine.frozen && settings.freezeOnMeteredNetwork && onMeteredNetwork {
            return "Transmission: frozen on a hotspot or Low Data Mode network"
        }
        if engine.isBound(to: vpn) {
            guard let bindingCheck, bindingCheck.checked > 0 else { return "Transmission: VPN only" }
            let outside = bindingCheck.outsideVPN.count
            if outside > 0 { return "Transmission: \(connections(outside)) outside the VPN" }
            return "Transmission: VPN only (\(connections(bindingCheck.checked)) checked)"
        }
        if vpn == nil { return engine.frozen ? "Transmission: frozen until VPN is back" : "Transmission: cut off until VPN is back" }
        return "Transmission: restarting to bind to VPN…"
    }

    private func connections(_ count: Int) -> String {
        count == 1 ? "1 connection" : "\(count) connections"
    }

    private func eventsMenu() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let entries = eventLog.entries.suffix(20).reversed()
        if entries.isEmpty {
            submenu.addItem(label("No events yet"))
        }
        for entry in entries {
            let time = Calendar.current.isDateInToday(entry.date)
                ? entry.date.formatted(date: .omitted, time: .shortened)
                : entry.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            submenu.addItem(label("\(time)   \(entry.text)"))
        }
        if !entries.isEmpty {
            submenu.addItem(.separator())
            submenu.addItem(item("Clear", #selector(clearEvents)))
        }

        let parent = NSMenuItem(title: "Recent Events", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    /// Where the kill switch is on: everywhere, or only in the chosen countries.
    /// Lists the ones chosen and where the Mac is, with every other country
    /// under Other Countries.
    private func countriesMenu() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let active = settings.activeCountries
        submenu.addItem(item("Everywhere", #selector(selectEverywhere), checked: active.isEmpty))
        submenu.addItem(.separator())

        var codes = active
        if let country { codes.insert(country) }
        for row in countryRows(codes, active: active) { submenu.addItem(row) }

        let others = countryLookup.countryCodes.subtracting(codes)
        if !others.isEmpty {
            submenu.addItem(.separator())
            let othersMenu = NSMenu()
            othersMenu.autoenablesItems = false
            for row in countryRows(others, active: active) { othersMenu.addItem(row) }
            let othersItem = NSMenuItem(title: "Other Countries", action: nil, keyEquivalent: "")
            othersItem.submenu = othersMenu
            submenu.addItem(othersItem)
        }

        let parent = NSMenuItem(title: "Kill Switch Active In", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.isEnabled = settings.enabled
        return parent
    }

    /// One checkable row per country, sorted by name.
    private func countryRows(_ codes: Set<String>, active: Set<String>) -> [NSMenuItem] {
        codes.map { ($0, Locale.current.localizedString(forRegionCode: $0) ?? $0) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            .map { code, name in
                let row = item(code == country ? "\(name) (you're here)" : name, #selector(toggleCountry(_:)),
                               checked: active.contains(code))
                row.representedObject = code
                return row
            }
    }

    private func interfaceMenu() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let selection = settings.vpnSelection

        submenu.addItem(item("Automatic (whatever carries internet traffic)", #selector(selectInterface(_:)),
                             checked: selection == .automatic))
        submenu.addItem(.separator())

        var rows = VPNDetector.candidates(in: interfaces).map { ($0.name, "\($0.name) (\($0.ipv4[0]))") }
        if case .interface(let pinned) = selection, !rows.contains(where: { $0.0 == pinned }) {
            rows.append((pinned, "\(pinned) (not connected)"))
        }
        if rows.isEmpty {
            submenu.addItem(label("No VPN interfaces found"))
        }
        for (name, title) in rows {
            let row = item(title, #selector(selectInterface(_:)), checked: selection == .interface(name))
            row.representedObject = name
            submenu.addItem(row)
        }

        let parent = NSMenuItem(title: "VPN Interface", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func iconStyleMenu() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (style, title) in [(MenuBarIconStyle.flagWithPole, "Flag with Pole"), (MenuBarIconStyle.flagOnly, "Flag Only")] {
            let row = item(title, #selector(selectIconStyle(_:)), checked: settings.menuBarIcon == style)
            row.representedObject = style.rawValue
            row.image = menuBarIcon(style, slashed: false)
            submenu.addItem(row)
        }

        let parent = NSMenuItem(title: "Menu Bar Icon", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func label(_ title: String, indent: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.indentationLevel = indent
        return item
    }

    private func item(_ title: String, _ action: Selector, checked: Bool = false, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.state = checked ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        settings.enabled = !settings.enabled
        refresh()
    }

    @objc private func selectEverywhere() {
        settings.activeCountries = []
        countryApplies = nil // the change is the user's, so no notification
        refresh()
    }

    /// A deliberate choice of where you are, so it takes effect right away.
    @objc private func toggleCountry(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        var active = settings.activeCountries
        if active.remove(code) == nil { active.insert(code) }
        settings.activeCountries = active
        countryConfirmation.confirm()
        countryApplies = nil // the change is the user's, so no notification
        refresh()
    }

    @objc private func toggleFreeze() {
        settings.freezeWhileDown = !settings.freezeWhileDown
        refresh()
    }

    @objc private func toggleFreezeOnMeteredNetwork() {
        settings.freezeOnMeteredNetwork = !settings.freezeOnMeteredNetwork
        refresh()
    }

    @objc private func toggleKeepAwake() {
        settings.keepAwake = !settings.keepAwake
        refresh()
    }

    @objc private func clearEvents() {
        eventLog.clear()
    }

    @objc private func selectInterface(_ sender: NSMenuItem) {
        settings.vpnSelection = (sender.representedObject as? String).map(VPNSelection.interface) ?? .automatic
        refresh()
    }

    @objc private func selectIconStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = MenuBarIconStyle(rawValue: raw)
        else { return }
        settings.menuBarIcon = style
        updateIcon()
    }

    @objc private func openTransmission() {
        Transmission.launch()
    }

    @objc private func quitTransmission() {
        perform(engine.quitRequested())
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn't change the login item"
            alert.runModal()
        }
    }

    /// Asked twice so it can't happen by accident. Only from the menu: logout
    /// and shutdown don't go through here.
    @objc private func quit() {
        NSApp.activate(ignoringOtherApps: true)
        guard confirmQuit("Quit PirateSwitch?",
                          "Transmission stays bound to the VPN, but nothing will freeze it when the VPN drops "
                          + "or restart it when the VPN's address changes."),
              confirmQuit("Are you sure?",
                          "Freezing on a hotspot, keeping the Mac awake and checking Transmission's connections "
                          + "stop too, until you open PirateSwitch again.")
        else { return }
        NSApp.terminate(nil)
    }

    /// Return keeps it running (the first button is the default); quitting
    /// takes a click, so ⌘Q followed by Return twice doesn't quit.
    private func confirmQuit(_ message: String, _ detail: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// A kill switch only helps if it's running, so start at login by default.
    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key), Bundle.main.bundleIdentifier != nil else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }
}
