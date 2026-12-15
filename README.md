# WattBar

See your home's solar production, grid import and export, and consumption from your Mac's menu bar, straight from the devices on your network. No cloud, no account.

- **WattBar**: a menu bar app with live power, today's production and consumption curve, and the last 7 days
- **`wattbar`**: a command-line tool for the same data, daily and hourly history, and a background logger

![WattBar menu bar app](docs/menubar.png)

WattBar thinks in **roles**, not brands: *solar* (an inverter), *grid* (a meter on your digital electricity meter) and *battery*. Each supported device has a small driver that translates its local API, so the app, history and charts work the same whatever hardware you have.

| Device | Kind | Role | Needs |
|---|---|---|---|
| APsystems EZ1 microinverter (EZ1-M, EZ1-H …) | `apsystems-ez1` | solar | *Local Mode* on in the AP EasyPower app (Settings → Local Mode → Continuous) |
| HomeWizard P1 Meter | `homewizard-p1` | grid | *Local API* on in the HomeWizard Energy app (Settings → Meters → your meter) |

With a grid meter you also see house consumption, how much of it your own panels cover, and, in Belgium, the quarter-hour average and monthly peak used for the capacity tariff.

## Install

Requires macOS 14 or later and Xcode (or the Swift toolchain).

```sh
git clone https://github.com/crispclean/wattbar.git
cd wattbar
./install.sh
```

This builds and installs `~/.local/bin/wattbar` (put `~/.local/bin` on your `PATH`) and `~/Applications/WattBar.app`, and opens the app.

Click the menu bar item and choose **Add devices…**. This opens the *WattBar Devices* window, which scans your network for supported devices; add the ones it finds, or enter one by its IP address. It checks the connection before saving and tells you what to look at if a device doesn't answer. Then click **Start recording** to keep history, and tick **Open at login** in the menu bar panel.

Later, **Devices** at the bottom of the panel opens the same window to scan again, add, rename or remove devices. Renaming a device keeps its history.

Prefer the terminal? The same in commands:

```sh
wattbar devices scan
wattbar devices add apsystems-ez1 192.168.1.194
wattbar devices add homewizard-p1 192.168.1.6
wattbar service install
```

Run `./install.sh` again after pulling changes.

## The `wattbar` command

```
$ wattbar
Solar        91 W   Panel 1 43 W · Panel 2 48 W
Grid        176 W   from grid · L1 168 W · L2 7 W · L3 0 W
House       267 W   in use (solar + grid − battery)
Today      0.66 kWh solar · 2.10 kWh imported · 0.05 kWh exported · 23 % self-sufficient

ez1 · APsystems EZ1 · 192.168.1.194
  Today        0.657 kWh since start-up
  Lifetime     71.7 kWh

p1 · HomeWizard P1 Meter · 192.168.1.6
  Quarter-hour 414 W average so far
  Month peak   2.68 kW · 6 Dec 09:30
  Meter        681.5 kWh imported · 6.7 kWh exported
  Wi-Fi        36 % · weak signal
```

| Command | What it does |
|---|---|
| `wattbar` | Power now per role, house use, today's totals, device details |
| `wattbar watch [-i 5]` | A line every few seconds |
| `wattbar history [-d 14]` | Per day: solar, import, export, use, self-sufficiency |
| `wattbar day [YYYY-MM-DD]` | Hour by hour |
| `wattbar export > readings.csv` | Every reading as CSV |
| `wattbar json` | All devices' readings as JSON, for scripts |
| `wattbar info [DEVICE]` | Firmware, Wi-Fi and other device facts |
| `wattbar devices` | List devices and whether they answer |
| `wattbar devices scan` | Find supported devices on your network |
| `wattbar devices add KIND HOST [--name N] [--role R]` | Add a device |
| `wattbar devices remove NAME` | Remove one (its history stays) |
| `wattbar devices rename NAME NEW` | Rename one, with its history |
| `wattbar devices kinds` | Supported device kinds |
| `wattbar control DEVICE on\|off\|limit [W]` | Switch an inverter's output or set its limit |
| `wattbar service install\|uninstall\|status` | The background logger |

Devices live in `~/.config/wattbar/config.json`, shared by the app's Devices window and the command:

```json
{ "devices": [
  { "name": "ez1", "kind": "apsystems-ez1", "host": "192.168.1.194" },
  { "name": "p1",  "kind": "homewizard-p1", "host": "192.168.1.6" }
] }
```

Several devices can share a role (two inverters are added up). `"role"` overrides a driver's default.

## History

The devices keep no history you can read, so the logger records every device once a minute into SQLite (`~/.local/share/wattbar/history.db`). It runs while you're logged in and your Mac is awake and on the same network.

```
$ wattbar history
date           solar  import  export    used    own
Sat, 12 Dec     1.71    4.10    0.35    5.46    25 %
Sun, 13 Dec     1.49    3.86    0.12    5.23    26 %
```

All in kWh. *used* = solar + import − export (± battery); *own* is the share of use that didn't come from the grid.

Totals come from the devices' energy counters, not from adding up readings, so they stay right when the Mac sleeps: energy produced or used meanwhile is counted when it wakes. To log while plugged in with the display off, turn on *System Settings → Battery → Options → Prevent automatic sleeping on power adapter when the display is off*.

## Adding a device

A driver is one file in `Sources/WattCore/Drivers/`: it reads the device's local API and returns a `Reading`. Add it to `Drivers.all`. Give it a `probe` (a port, a path, and a check on the answer) and the network scan finds it too.

```swift
public struct MyBattery: Driver {
    public static let kind = "acme-battery"
    public static let title = "Acme Battery"
    public static let role = Role.battery
    public static let hint = "Is its local API switched on?"

    let host: String
    public init(host: String) { self.host = host }

    public static let probe: Probe? = Probe(port: 80, path: "/info") { data in
        String(decoding: data, as: UTF8.self).contains("acme") ? "Acme Battery" : nil
    }

    public func read() async throws -> Reading {
        let s = try await HTTP.json(Status.self, from: "http://\(host)/status")
        return Reading(power: s.watts,                 // + charging, − discharging
                       energyIn: s.chargedKWh,         // counters, if the device has them
                       energyOut: s.dischargedKWh,
                       stateOfCharge: s.percent,
                       details: [Detail("Temperature", "\(s.celsius) °C")])
    }
}
```

| Role | `power` | `energyIn` | `energyOut` |
|---|---|---|---|
| solar | production | produced (kWh) | — |
| grid | + importing, − exporting | imported | exported |
| battery | + charging, − discharging | charged | discharged |

Devices without energy counters work too: their energy is calculated from power over time. `swift test` runs the energy calculations' tests.

Requests go through `/usr/bin/curl` (`HTTP.get`) rather than URLSession. macOS Local Network privacy blocks background (launchd) processes and ad-hoc signed apps from reaching LAN devices, but Apple's own `curl` is allowed through.

## Device APIs

**APsystems EZ1** serves JSON on port 8050: `/getOutputData` (`p1`, `p2` watts per input; `e1`, `e2` kWh since this morning's start-up; `te1`, `te2` lifetime kWh), `/getDeviceInfo`, `/getAlarm`, `/getOnOff` and `/setOnOff?status=0|1` (0 = on), `/getMaxPower` and `/setMaxPower?p=W`. It switches off at night.

**HomeWizard P1 Meter** [local API](https://api-documentation.homewizard.com/) v1 serves `/api/v1/data`: net power (`active_power_w`, negative when exporting) and per phase, meter totals (`total_power_import_kwh`, `total_power_export_kwh`), and in Belgium the quarter-hour average (`active_power_average_w`) and monthly peak (`montly_power_peak_w`, spelled that way by the API).

**Security:** neither API has authentication. Anyone on your network can read them and switch the inverter off. Don't port-forward them to the internet; use a VPN into your home network instead.

## Upgrading from ez1-monitor

This project used to be `ez1-monitor`, with a Python `ez1` command and an `EZ1Bar` app. `./install.sh` replaces them: it converts `~/.config/ez1/config.json` into the device list, imports `~/.local/share/ez1/history.db` into the new database (the old one is left in place), and swaps the old logger and app for the new ones. If you had ticked *Open at login* for EZ1Bar, remove its entry under *System Settings → General → Login Items*.

## Disclaimer

Not affiliated with or endorsed by APsystems or HomeWizard. Tested with an EZ1-M on firmware EZ1 1.12.3 and a P1 Meter (HWE-P1) on firmware 6.05 with a three-phase Belgian meter. Use the control commands at your own risk.

## License

MIT
