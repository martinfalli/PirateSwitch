# PirateSwitch

A small macOS menu bar app that cuts [Transmission](https://transmissionbt.com) off the internet whenever your VPN is down. Only Transmission is affected, and it isn't quit: it just can't send or receive a single packet outside the VPN.

## How it works

**1. Kernel binding (the actual kill switch).** The app sets Transmission's hidden `BindAddressIPv4` / `BindAddressIPv6` preferences so every Transmission socket (peers, trackers, DHT, uTP, web seeds) is bound to the VPN's address. The macOS kernel enforces that binding:

- While the VPN is up, packets from that address are only routed through the VPN interface.
- The moment the VPN drops, its address disappears. TCP connections stop sending, UDP sends fail, new connections can't be made, and the IP layer drops anything with that source address (`EADDRNOTAVAIL`). There is no gap to wait out, because none of this depends on the app noticing the VPN drop.

IPv6 is bound to an address that never exists, so Transmission can't use IPv6 at all and nothing can bypass the VPN that way.

**2. Freeze.** Name lookups go through the system resolver, not Transmission's own sockets, so the binding can't stop them. When the VPN drops, the app freezes Transmission (`SIGSTOP`) within milliseconds, so it doesn't even look up a tracker name. Transmission keeps all its state. Its window just stops responding until the VPN is back, and then it's resumed where it was. It's also frozen as the Mac goes to sleep, and after waking it's only resumed once the VPN is confirmed to be back, so it can't do anything in the moments before the VPN reconnects. You can turn this off under **Freeze Transmission While VPN Is Down** if you'd rather keep its window usable. Peers and trackers stay cut off by the binding either way.

**Binding check.** Rather than trusting that Transmission honored its binding, the app looks at Transmission's open connections every second while the VPN is up, and the menu says how many it checked. If one isn't on the VPN address, the menu lists it and you get a notification. The usual culprits are Transmission's own port mapping (NAT-PMP or UPnP), which talks to your router, and local peer discovery, which announces your torrents on the local network. For those, the menu says which it is and which Transmission setting turns it off: **Automatically map port** under Network, and local peer discovery under Peers. Neither is any use behind a VPN.

**Restarts.** Transmission reads its binding only at launch, so it's restarted in three cases:

- The VPN comes back with a different address. Many WireGuard-based VPNs keep the same one.
- Transmission was started without the binding: before PirateSwitch was installed, or while the VPN was down.
- You turn **Kill Switch** off, so it gets normal internet again.

In the first two cases the restart only happens with the VPN up, and the old Transmission can't reach anything in the meantime.

**Hotspot.** On a Personal Hotspot or a network in Low Data Mode, Transmission is frozen so it doesn't use up mobile data, and resumed once you're on another network. This also works while the kill switch is turned off or paused in a country. Turn this off under **Freeze Transmission on Hotspot or Low Data Mode**.

**Countries.** Under **Kill Switch Active In** you can limit the kill switch to some countries, say Germany. The menu lists the countries you chose and the one you're in, and **Other Countries** has the rest. Everywhere else it's paused, and Transmission uses your normal connection (it's restarted without the binding, like turning **Kill Switch** off). The country comes from the Mac's time zone, so it needs **Set time zone automatically** on in **System Settings → General → Date & Time**, and no location permission. A time zone that doesn't belong to one country counts as a country where the kill switch is on.

The time zone can still be the old country's for a while after you arrive somewhere. So where the kill switch is paused, Transmission is frozen as the Mac goes to sleep, and for up to a minute after it wakes, PirateSwitch starts or the Mac joins a network it hasn't seen before. That ends as soon as the time zone changes, or the Mac is back on a network where the same country was confirmed before (recognized by its router), like your home Wi-Fi. So at home it only lasts until the Wi-Fi reconnects. A hotspot goes wherever you go, so it isn't recognized this way.

**Keep awake.** While Transmission is open and connected through the VPN (or anywhere, while the kill switch is off or paused), the Mac doesn't go to sleep on its own, like with Amphetamine or `caffeinate -i`, so downloads keep going while you're away. The display still turns off, and closing the lid or choosing **Sleep** still puts the Mac to sleep. Turn it off under **Keep Mac Awake While Downloading**.

The VPN is detected automatically as the tunnel interface (`utun`, `ipsec`, `ppp`, `tun`, `wg`…) that currently carries your internet traffic. If that guesses wrong, pick the interface under **VPN Interface** in the menu.

| Menu bar icon | Meaning |
| --- | --- |
| Pirate flag | VPN connected, Transmission bound to it |
| Pirate flag, struck through | VPN down, Transmission cut off |
| Pirate flag, greyed out | Kill switch turned off, or paused in this country |

Under **Menu Bar Icon** you can switch between the flag with its pole and the flag alone.

**Recent Events** in the menu lists the last VPN drops and reconnects, sleeps and wakes, and what happened to Transmission, with times. It's kept across restarts, so you can spot a VPN that keeps dropping.

Notes:
- **Quit PirateSwitch** asks twice, so it doesn't happen by accident. In both dialogs, Return keeps it running.
- Quitting PirateSwitch unfreezes Transmission if it's bound: it still only works over the same VPN address. With the kill switch on, a frozen Transmission that isn't bound is quit instead, since nothing else would keep it off the internet. Turn **Kill Switch** off to give Transmission normal internet again.
- On logout/shutdown, with the kill switch on, a frozen Transmission is killed rather than resumed, so it can't contact anything outside the VPN on its way out.
- **Quit Transmission** in the menu quits it as its own Quit would, and it isn't reopened, even if it was being restarted. A frozen Transmission is killed instead, for the same reason as above.

## Install

Requires an Apple Silicon Mac with macOS 13+, and Xcode. With Xcode 26 or later selected (`xcode-select -p`), the app gets the Liquid Glass icon; otherwise it gets a flat version of the same icon.

```sh
scripts/build-app.sh --install
```

This builds `build/PirateSwitch.app`, copies it to `/Applications` and opens it. It turns on **Launch at Login** on first run (toggle it in the menu).

Upgrading from Download Switch (the old name): the script removes the old app. Its login item may linger in **System Settings → General → Login Items**; remove it there.

A prebuilt zip is also attached to each [GitHub Actions run](../../actions). It's ad-hoc signed, so macOS will block it the first time: open it, then allow it in **System Settings → Privacy & Security → Open Anyway**.

## Uninstall

Turn **Kill Switch** off (this removes the binding from Transmission), quit the app and delete it. If you deleted it first, run:

```sh
defaults delete org.m0k.transmission BindAddressIPv4
defaults delete org.m0k.transmission BindAddressIPv6
```

## Development

```sh
swift test               # decision logic tests
swift run PirateSwitch   # run without bundling (no notifications, SF Symbol icon)
```

`Sources/PirateSwitchCore` holds the pure logic (VPN detection, kill switch state machine); `Sources/PirateSwitch` is the AppKit menu bar app.

The artwork is generated from simple shapes by `Icon/generate.py` (`pip install shapely cairosvg pillow`): the Liquid Glass app icon layers in `Icon/AppIcon.icon`, the flat fallback `Resources/AppIcon.icns` and the menu bar templates `Resources/MenuBarFlag*.pdf`. Open `Icon/AppIcon.icon` in Icon Composer to tweak the glass effects. Its `icon.json` sets the colors: a black flag on white in light mode, white on black in dark mode. The flat fallback has only the dark version.
