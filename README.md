# WattBar

Solar, grid and battery power in your Mac's menu bar, read straight from the devices on your network. No cloud, no account.

<img src="docs/panel.png" width="372" alt="WattBar menu bar panel">

## Features

- **Live:** solar production, grid import and export, battery and house use, every 10 seconds.
- **History:** today, 7 days, month and year, each compared with the period before.
- **Euros:** what your energy cost and what solar saved, at fixed prices or a dynamic contract's market price.
- **Market prices:** now, today and tomorrow, with the cheapest hours and when exporting costs money.
- **Capacity tariff:** the quarter-hour average and month peak, with a warning before a new peak.
- **Surplus:** a notification when solar power goes to the grid, a good moment for the dishwasher.
- **Negative prices:** turns the EZ1 down to what the house uses while exporting costs money.
- **Easy setup:** finds your devices on the network, and says why one doesn't answer.
- **Copy Diagnostics:** a report to send to whoever helps you.
- **`wattbar` command:** all of it in the terminal, plus the background logger that records history.
- **Updates:** tells you about a new version and installs it with Homebrew.

## Supported devices

| Device | Role | Switch on |
|---|---|---|
| APsystems EZ1 | solar | *Local Mode* in the AP EasyPower app |
| HomeWizard P1 Meter | grid | *Local API* in the HomeWizard Energy app |
| Huawei SUN2000, with its power meter and LUNA2000 battery | solar, grid, battery | *Modbus-TCP* for the SDongle (FusionSolar app, installer login) |
| Huawei FusionSolar plant, through its Kiosk link (cloud, about 5 minutes behind) | solar | In FusionSolar: your plant → *Kiosk* → copy the link. No installer rights needed |
| Fronius inverter, with its Smart Meter and battery | solar, grid, battery | *Solar API* in the inverter's web interface |
| SMA inverter | solar | *Modbus TCP server* in the inverter's web interface |
| Shelly Pro 3EM, 3EM-63, Pro EM, EM Gen3, EM, 3EM | grid | Nothing |
| Enphase IQ Gateway, with consumption CTs | solar, grid | A token from [entrez.enphaseenergy.com](https://entrez.enphaseenergy.com) (firmware 7 and later) |

Only the EZ1 and P1 are tested on real devices; the others follow their makers' API documentation. When a device doesn't answer, WattBar shows the steps to switch it on. `wattbar devices kinds` lists the names to use in the terminal.

## Install

Needs a Mac with macOS 14 (Sonoma) or later, on the same network as your devices.

### 1. Prepare your devices

Switch on each device's local API, as listed in the table above: *Local Mode* for the APsystems EZ1, *Local API* for the HomeWizard P1 Meter. Then give each device a fixed IP address in your router (a DHCP reservation), so WattBar keeps finding it.

### 2. Install WattBar

With [Homebrew](https://brew.sh) (install that first if you don't have it):

```sh
brew install --cask crispclean/wattbar/wattbar
```

This puts **WattBar** in your Applications folder and the `wattbar` command on your `PATH`, for Apple silicon and Intel Macs.

### 3. Open it the first time

WattBar isn't notarized by Apple, so macOS asks you to approve it once:

1. Open **WattBar** from Applications. macOS says it *can't verify that WattBar is free of malware*: click **Done** (not *Move to Trash*).
2. Open **System Settings → Privacy & Security**, scroll down to *Security*, and click **Open Anyway** next to WattBar. Confirm with your password or Touch ID.
3. Open WattBar again and click **Open** if asked. Its icon appears in the menu bar.

That one approval also covers the `wattbar` command.

### 4. Add your devices

The first time WattBar opens, a welcome window scans your network and lists the supported devices it finds, all ticked: click **Add**. Then it offers to record history and to open at login, and you're done. Later, the **Devices** button in the panel opens the same scan, with **Add** next to each device or **Add all**. A device it doesn't find can be added by its IP address under *Add by IP address*: WattBar works out what it is. If nothing answers, it says why (no device at that address, local access switched off, or Huawei's restricted mode) and shows the steps to switch local access on for that brand.

Or in the terminal:

```sh
wattbar devices scan                  # find supported devices
wattbar devices add 192.168.1.194     # add what answers at an address
wattbar devices check 192.168.1.50    # what's there, or why nothing answers
```

The type can also be given: `wattbar devices add homewizard-p1 192.168.1.6`.

### 5. Start recording, and open at login

The welcome window does both. Otherwise:

- In the **Devices** window, click **Start recording**: a background logger then stores every device's reading once a minute, which gives you the charts and daily totals. (In the terminal: `wattbar service install`.)
- Under **Settings** in the panel, tick **Open at login**.

The logger runs while you're logged in and the Mac is awake on your home network; see [History](#history).

### Update and uninstall

```sh
brew update && brew upgrade --cask wattbar   # update; reopen WattBar afterwards
brew uninstall --cask wattbar           # remove the app and command, and stop the logger
brew uninstall --cask --zap wattbar     # also remove your devices, settings and history
```

WattBar tells you when there's a new version: a notification, and an *Update* bar in the panel that runs `brew upgrade` in Terminal and opens WattBar again. After an update macOS may ask for approval again (step 3). Releases are tagged `vX.Y.Z`; see the [changelog](CHANGELOG.md). `wattbar version` shows what's installed.

### Build it yourself

With Xcode or the Swift toolchain:

```sh
git clone https://github.com/crispclean/wattbar.git
cd wattbar
./install.sh        # again after pulling changes
```

This builds and installs `~/Applications/WattBar.app` and `~/.local/bin/wattbar` (add `~/.local/bin` to your `PATH`), and opens the app. A build of your own needs no approval. Moving to the Homebrew version later? Delete `~/.local/bin/wattbar` first, or it hides Homebrew's command.

### Troubleshooting

- **Asking someone for help:** Settings → **Copy Diagnostics** in the panel (or *Copy* at the bottom of the Devices window, or `wattbar diagnostics`) copies a report to paste into a message: WattBar's version, macOS, whether it records, and per device whether it answers, what it answered word for word, and why not. It holds your devices' addresses and serial numbers, but no tokens and no Wi-Fi name.
- **A device isn't found or shows offline:** `wattbar devices check IP-ADDRESS` tells why. Check that its local API is on, and that it's on the same network as your Mac (a guest network keeps them apart). The scan covers your Mac's own subnet; add a device elsewhere by its IP address. An inverter switches off at night, so it's offline after sunset.
- **`brew upgrade` says the latest version is already installed:** Homebrew refreshes its list at most once a day; run `brew update` first.
- **"WattBar can't be opened" or the `wattbar` command is killed:** approve the app as in step 3.
- **Gaps in the history:** the Mac was asleep or away from home. Totals still come out right, because they're taken from the devices' own counters.
- **Log:** `~/.local/share/wattbar/logger.log`; `wattbar service status` shows whether the logger runs.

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
| `wattbar history month\|year` | This month by day, this year by month, compared with last month or last year |
| `wattbar day [YYYY-MM-DD]` | Hour by hour |
| `wattbar export` / `json` | All readings as CSV / live readings as JSON |
| `wattbar prices` | Your tariff, the market price now and the cheapest two hours |
| `wattbar prices IMPORT EXPORT [CAPACITY]` | Fixed prices (€/kWh, capacity in € per kW a year) |
| `wattbar prices import\|export market FACTOR [ADD] [EXTRA]` | A formula: market × FACTOR + ADD €/MWh + EXTRA €/kWh |
| `wattbar prices billing quarter\|month` / `capacity N` / `off` | Dynamic or monthly average; capacity tariff; kWh only |
| `wattbar info [DEVICE]` | Firmware, Wi-Fi and other device facts |
| `wattbar devices [scan\|kinds]` | List devices, find them on the network, list supported kinds |
| `wattbar devices add HOST` | Add what answers at an address (a Huawei inverter with its meter and battery) |
| `wattbar devices add KIND HOST [--name N] [--role R] [--token T]` | Add a device of a given kind (`--token` for an Enphase gateway) |
| `wattbar devices check HOST` | What's at an address, or why nothing answers and how to switch it on |
| `wattbar devices remove\|rename NAME [NEW]` | Remove (history stays) or rename (history follows) |
| `wattbar control DEVICE on\|off\|limit [W]` | Switch an inverter's output or set its limit |
| `wattbar service install\|uninstall\|status` | The background logger |
| `wattbar diagnostics` | A report to send to whoever helps you: versions, recording, each device's answers (no tokens) |

Devices are stored in `~/.config/wattbar/config.json`, shared by the app and the command. Several devices can share a role (two inverters are added up); `"role"` overrides a driver's default.

## History

The logger records every device once a minute into `~/.local/share/wattbar/history.db` (SQLite), while you're logged in and your Mac is awake on the same network. Totals come from the devices' energy counters, so energy produced or used while the Mac sleeps is counted when it wakes. To keep logging on power with the display off, turn on *System Settings → Battery → Options → Prevent automatic sleeping on power adapter when the display is off*.

## Adding a device

A driver is one file in `Sources/WattCore/Drivers/` that reads the device's local API and returns a `Reading`; add it to `Drivers.all`. A `probe` (port, path, check on the answer) lets the scan find it; `setup` (how to switch local access on) and `ports` let WattBar explain why it doesn't answer. `companions(host:)` lists a meter or battery read through the same device, and `tokenHelp` marks a device that wants a token (`init(host:token:)`).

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

The EZ1 (port 8050) and the P1 Meter ([API docs](https://api-documentation.homewizard.com/)) have no authentication: anyone on your network can read them and switch the inverter off. Don't port-forward them; use a VPN to reach home. Huawei's and SMA's Modbus TCP, Fronius's Solar API and Shelly's local API have no authentication either (Modbus also accepts commands), so the same applies. An Enphase token is sent to the gateway only, through curl's standard input so it doesn't show in the process list.

WattBar itself only talks to your devices, plus Energy-Charts for market prices when your tariff follows them, and GitHub a few times a day to see if there's a new version (GitHub sees your IP address; nothing about you or your devices is sent). Switch that off under Settings → *Check for Updates Automatically*.

## Upgrading from ez1-monitor

WattBar imports the old `~/.config/ez1/config.json` and `~/.local/share/ez1/history.db` by itself (the old database is left in place). `./install.sh` also replaces the old Python `ez1` command and EZ1Bar app; with Homebrew, delete those yourself. If EZ1Bar opened at login, remove it under *System Settings → General → Login Items*.

## Disclaimer

Not affiliated with APsystems or HomeWizard. Tested with an EZ1-M (firmware 1.12.3) and a P1 Meter HWE-P1 (firmware 6.05) on a three-phase Belgian meter. Use the control commands at your own risk.

## License

MIT
