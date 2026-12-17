# WattBar

Your home's solar production, grid import and export, and consumption in your Mac's menu bar, read straight from the devices on your network. No cloud, no account. Comes with `wattbar`, a command-line tool with history and a background logger.

<img src="docs/panel.png" width="372" alt="WattBar menu bar panel">

WattBar thinks in **roles**, not brands: *solar*, *grid* and *battery*. Each device has a small driver for its local API, so everything else works the same whatever hardware you have.

| Device | Kind | Role | Needs |
|---|---|---|---|
| APsystems EZ1 microinverter | `apsystems-ez1` | solar | *Local Mode* on in the AP EasyPower app (Settings → Local Mode → Continuous) |
| HomeWizard P1 Meter | `homewizard-p1` | grid | *Local API* on in the HomeWizard Energy app (Settings → Meters → your meter) |
| Huawei SUN2000 inverter | `huawei-sun2000` | solar | *Modbus-TCP* on for the SDongle, in the FusionSolar app with the installer login (Device commissioning → Settings → Communication configuration → Dongle parameter settings → Modbus-TCP: Enable (unrestricted)) |
| Huawei power meter, on a SUN2000 | `huawei-meter` | grid | As the SUN2000; add it with the inverter's IP address |
| Huawei LUNA2000 battery, on a SUN2000 | `huawei-luna2000` | battery | As the SUN2000; add it with the inverter's IP address |
| Fronius inverter (Symo, Primo, GEN24, Tauro …) | `fronius` | solar | *Solar API* on in the inverter's web interface (Communication → Solar API); on by default with a Datamanager |
| Fronius Smart Meter, on a Fronius inverter | `fronius-meter` | grid | As the inverter; add it with the inverter's IP address. It must sit at the grid connection |
| Fronius battery, on a hybrid inverter (GEN24, Symo Hybrid) | `fronius-battery` | battery | As the inverter; add it with the inverter's IP address |
| SMA inverter (Sunny Boy, Sunny Tripower …) | `sma-inverter` | solar | *Modbus TCP server* on in the inverter's web interface (Device parameters → External communication → Modbus) |
| Shelly Pro 3EM, 3EM-63, Pro EM, EM Gen3, EM, 3EM | `shelly-em` | grid | Nothing; clamps on the grid cables, and no password on the Shelly |
| Enphase IQ Gateway (Envoy) | `enphase-envoy` | solar | With firmware 7 or later, a token from [entrez.enphaseenergy.com](https://entrez.enphaseenergy.com) (your Enlighten login), pasted in once |
| Enphase consumption CTs, on an IQ Gateway | `enphase-meter` | grid | As the gateway, with consumption CTs installed |

The Huawei, Fronius, SMA, Shelly and Enphase kinds are new and not yet tested on a real installation: they follow each maker's API documentation. The scan, and adding by IP address, find an inverter and add its power meter and battery with it (on a Huawei inverter's own Wi-Fi, use `192.168.1.50:6607`). An Enphase gateway asks for its token when you add it; the token stays in your config file, readable only by you. A Shelly Pro 3EM adds up its three phases' counters, where a Belgian digital meter nets them, so its import and export can come out a little higher than your bill's.

With a grid meter you also see house consumption, how much your own panels cover, and, in Belgium, the quarter-hour average and monthly peak behind the capacity tariff.

- **History:** today hour by hour, the last 7 days, this month by day and this year by month, each compared with the same stretch a period earlier (the week before, last month to the same day, last year to the same date) once that was recorded.
- **Euros:** enter your prices (Devices window, or `wattbar prices`) and WattBar shows what your energy cost and what your solar saved, per day, week, month and year, and what this month's peak costs in capacity tariff. Prices are fixed, or a formula on the market price from your contract's price list (in Belgium: Belpex × factor + addition, plus network costs and taxes), billed per quarter-hour (dynamic contract) or at the month's average. Market prices come from [Energy-Charts](https://energy-charts.info) (Fraunhofer ISE); the panel then shows the price now, today and tomorrow, the cheapest two hours, and when exporting costs money.
- **Notifications** (Settings → Notifications): before a quarter-hour sets a new month peak, with how much you may still use until the quarter ends; and when solar power has gone to the grid for 10 minutes, a good moment for the dishwasher or the water heater.
- **Solar turned down at negative prices** (Settings → *Turn Solar Down When Export Costs Money*, off by default): with a dynamic contract whose export price follows the market per quarter-hour, that price goes below zero on sunny, windy afternoons, and every kWh sent to the grid costs money. WattBar then limits the APsystems EZ1 to what the house uses (plus 50 W: importing costs the full price with network costs and taxes, a little export at a negative price far less), follows the house every minute, and puts back the limit the inverter had once the price turns positive. A card in the panel shows it, with *Full Power* to stop it until the price turns positive, and a notification says when it starts and ends. Needs a grid meter, and WattBar running: before the Mac sleeps and when WattBar quits it goes back to full power, and after a crash at the next start. With a monthly indexed contract or a fixed export price, one quarter-hour's price doesn't change your bill, so the setting is off.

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
