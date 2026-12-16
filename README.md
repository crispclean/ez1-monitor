# WattBar

Your home's solar production, grid import and export, and consumption in your Mac's menu bar, read straight from the devices on your network. No cloud, no account. Comes with `wattbar`, a command-line tool with history and a background logger.

<img src="docs/panel.png" width="372" alt="WattBar menu bar panel">

WattBar thinks in **roles**, not brands: *solar*, *grid* and *battery*. Each device has a small driver for its local API, so everything else works the same whatever hardware you have.

| Device | Kind | Role | Needs |
|---|---|---|---|
| APsystems EZ1 microinverter | `apsystems-ez1` | solar | *Local Mode* on in the AP EasyPower app (Settings → Local Mode → Continuous) |
| HomeWizard P1 Meter | `homewizard-p1` | grid | *Local API* on in the HomeWizard Energy app (Settings → Meters → your meter) |

With a grid meter you also see house consumption, how much your own panels cover, and, in Belgium, the quarter-hour average and monthly peak behind the capacity tariff.

## Install

Requires macOS 14+ and Xcode or the Swift toolchain. With [Homebrew](https://brew.sh), which builds it on your Mac:

```sh
brew install crispclean/wattbar/wattbar
ln -sfn "$(brew --prefix wattbar)/WattBar.app" ~/Applications/WattBar.app
open ~/Applications/WattBar.app
```

`brew upgrade` updates both the app and the `wattbar` command; quit and reopen the app afterwards.

Or from a clone, which installs `~/Applications/WattBar.app` and `~/.local/bin/wattbar` (add `~/.local/bin` to your `PATH`) and opens the app:

```sh
git clone https://github.com/crispclean/wattbar.git
cd wattbar
./install.sh        # again after pulling changes
```

Releases are tagged `vX.Y.Z`; see the [changelog](CHANGELOG.md). `wattbar version` shows what's installed.

Click the menu bar item, choose **Add devices…**, and add what the network scan finds, or enter an IP address. Then click **Start recording** and tick **Open at login**. **Devices** in the panel's footer reopens the window to add, rename or remove devices.

Or in the terminal:

```sh
wattbar devices scan
wattbar devices add apsystems-ez1 192.168.1.194
wattbar service install
```

## The `wattbar` command

```
$ wattbar
Solar        91 W   Panel 1 43 W · Panel 2 48 W
Grid        176 W   from grid · L1 168 W · L2 7 W · L3 0 W
House       267 W   in use (solar + grid − battery)
Today      0.66 kWh solar · 2.10 kWh imported · 0.05 kWh exported · 23 % self-sufficient
```

| Command | What it does |
|---|---|
| `wattbar` | Power now, today's totals, device details |
| `wattbar watch [-i 5]` | A line every few seconds |
| `wattbar history [-d 14]` | Per day: solar, import, export, use, self-sufficiency (kWh) |
| `wattbar day [YYYY-MM-DD]` | Hour by hour |
| `wattbar export` / `json` | All readings as CSV / live readings as JSON |
| `wattbar info [DEVICE]` | Firmware, Wi-Fi and other device facts |
| `wattbar devices [scan\|kinds]` | List devices, find them on the network, list supported kinds |
| `wattbar devices add KIND HOST [--name N] [--role R]` | Add a device |
| `wattbar devices remove\|rename NAME [NEW]` | Remove (history stays) or rename (history follows) |
| `wattbar control DEVICE on\|off\|limit [W]` | Switch an inverter's output or set its limit |
| `wattbar service install\|uninstall\|status` | The background logger |

Devices are stored in `~/.config/wattbar/config.json`, shared by the app and the command. Several devices can share a role (two inverters are added up); `"role"` overrides a driver's default.

## History

The logger records every device once a minute into `~/.local/share/wattbar/history.db` (SQLite), while you're logged in and your Mac is awake on the same network. Totals come from the devices' energy counters, so energy produced or used while the Mac sleeps is counted when it wakes. To keep logging on power with the display off, turn on *System Settings → Battery → Options → Prevent automatic sleeping on power adapter when the display is off*.

## Adding a device

A driver is one file in `Sources/WattCore/Drivers/` that reads the device's local API and returns a `Reading`; add it to `Drivers.all`. A `probe` (port, path, check on the answer) lets the scan find it.

```swift
public struct MyBattery: Driver {
    public static let kind = "acme-battery"
    public static let title = "Acme Battery"
    public static let role = Role.battery
    public static let hint = "Is its local API switched on?"
    public static let probe: Probe? = Probe(port: 80, path: "/info") { data in
        String(decoding: data, as: UTF8.self).contains("acme") ? "Acme Battery" : nil
    }

    let host: String
    public init(host: String) { self.host = host }

    public func read() async throws -> Reading {
        let s = try await HTTP.json(Status.self, from: "http://\(host)/status")
        return Reading(power: s.watts, energyIn: s.chargedKWh, energyOut: s.dischargedKWh,
                       stateOfCharge: s.percent)
    }
}
```

| Role | `power` | `energyIn` | `energyOut` |
|---|---|---|---|
| solar | production | produced (kWh) | — |
| grid | + importing, − exporting | imported | exported |
| battery | + charging, − discharging | charged | discharged |

Counters are optional: without them energy is calculated from power over time. `swift test` runs the tests.

Requests go through `/usr/bin/curl` rather than URLSession, because macOS Local Network privacy blocks launchd processes and ad-hoc signed apps from reaching LAN devices, but lets Apple's `curl` through.

## Security

The EZ1 (port 8050) and the P1 Meter ([API docs](https://api-documentation.homewizard.com/)) have no authentication: anyone on your network can read them and switch the inverter off. Don't port-forward them; use a VPN to reach home.

## Upgrading from ez1-monitor

`./install.sh` replaces the old Python `ez1` command and EZ1Bar app, and imports their config and history (the old database is left in place). If EZ1Bar opened at login, remove it under *System Settings → General → Login Items*.

## Disclaimer

Not affiliated with APsystems or HomeWizard. Tested with an EZ1-M (firmware 1.12.3) and a P1 Meter HWE-P1 (firmware 6.05) on a three-phase Belgian meter. Use the control commands at your own risk.

## License

MIT
