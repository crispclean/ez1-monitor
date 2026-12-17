# Changelog

## 2.14.0 (2026-12-17)

- Solar turned down at negative prices: with a dynamic export price (a market formula billed per quarter-hour), WattBar can limit the APsystems EZ1 to what the house uses while exporting costs money, and put back its own limit once the price turns positive. Settings → *Turn Solar Down When Export Costs Money*, off by default. A card in the panel shows the limit, the price and until when, with *Full Power* to stop it; notifications say when it starts and ends. The inverter goes back to full power before the Mac sleeps, when WattBar quits, and after a crash at the next start. Limits change by 50 W or more, at most once a minute (sooner when the house needs more).

## 2.13.0 (2026-12-17)

- A welcome window on the first start (and while no device is added): it scans the network, lists what it finds, ticked, and adds them in one click. Then it offers to record history and to open WattBar at login. When nothing answers, it says what to switch on per brand, and offers to add by address.
- Copy Diagnostics, under Settings in the panel and at the bottom of the Devices window (`wattbar diagnostics` in the terminal): a report to paste into a message to whoever helps you. WattBar's version and macOS, whether it records and since when, per device whether it answers and what it answered word for word (every request and Modbus register), why one doesn't answer, and the logger's last events. Tokens and Wi-Fi names are left out.

## 2.12.0 (2026-12-17)

- Month and year: the history card has *Today*, *7 Days*, *Month* (by day) and *Year* (by month), with what your energy cost and solar saved over that period. `wattbar history month` and `wattbar history year` show the same in the terminal.
- Each period is compared with the same stretch a period earlier: the week before, last month up to the same day, last year up to the same date. The comparison appears once that stretch was recorded from its start.
- Days that are over are added up once and kept, so the year view stays quick. Market prices are fetched back to the start of the year (or of your recording) for the year's euros.
- More brands, from their API documentation (not yet tested on real installations):
  - **Fronius** inverters through the Solar API, with the Smart Meter and a hybrid inverter's battery (`fronius`, `fronius-meter`, `fronius-battery`). The scan finds the inverter and adds the meter and battery with it.
  - **SMA** inverters through Modbus TCP (`sma-inverter`), found by the scan once Modbus is switched on.
  - **Shelly** energy meters on the grid cables: Pro 3EM, 3EM-63, Pro EM, EM Gen3, and the first-generation EM and 3EM (`shelly-em`).
  - **Enphase IQ Gateway** with its production and consumption CTs (`enphase-envoy`, `enphase-meter`). Firmware 7 and later want a token: the Devices window asks for it, or `wattbar devices add IP --token TOKEN`. The config file is then readable only by you.

## 2.11.0 (2026-12-17)

- Prices can follow the market: a formula from your contract's price list (market price × factor + addition in €/MWh, plus network costs and taxes in €/kWh), for import and export, in the Devices window or with `wattbar prices import market 1 12 0.15`.
- Dynamic contracts are billed per quarter-hour: WattBar takes each quarter-hour's import and export from the meter's counters and its own market price. Monthly indexed contracts use the month's average.
- Day-ahead market prices (Belpex in Belgium) come from Energy-Charts, free and without an account, and are kept in `~/.local/share/wattbar/market-BE.json`. Tomorrow's arrive around 13:00.
- A Price card: the price now, today and tomorrow per quarter-hour, the cheapest two hours, and when exporting costs money. `wattbar prices` shows the same.
- When nothing answers at an address that isn't on the Mac's network, WattBar says so: on a hotspot or a guest network, the devices at home can't be reached.

## 2.10.0 (2026-12-17)

- Quarter-hour peak warning: a notification when this quarter-hour is heading for a new month peak (or above 2.5 kW, the capacity tariff's minimum), with how much you may still use until it ends. The Quarter-hour card shows the same forecast.
- Surplus notification: when solar power has gone to the grid for 10 minutes, above 500 W on average (Settings → Notifications: off, 200, 500, 1000 or 2000 W), at most once an hour.
- Euros: enter your prices in the Devices window (or `wattbar prices 0.30 0.04 53`) to see what your energy cost and what solar saved, today and over 7 days, and the capacity tariff for this month's peak. `wattbar` and `wattbar history` show them too.
- *Update* runs `brew update` before `brew upgrade`: Homebrew refreshes its list at most once a day, so on release day it didn't know the new version yet.

## 2.9.0 (2026-12-17)

- WattBar tells you when there's a new version: a notification (once per version) and an *Update* bar in the panel. *Update* runs `brew upgrade` in Terminal and opens WattBar again; without Homebrew it opens the download page.
- Settings → *Check for Updates…*, and *Check for Updates Automatically* (on; it asks GitHub a few times a day and sends nothing about you or your devices).

## 2.8.0 (2026-12-17)

- The network scan finds Huawei SUN2000 inverters too, with their power meter and battery: after the web scan it asks the addresses that exist on the Modbus ports (502, 6607). The scan still takes about five seconds.
- Add by IP address without choosing a type: *Detect automatically* in the Devices window, `wattbar devices add 192.168.1.50` in the terminal. A Huawei inverter comes with its meter and battery. *Add all* adds everything a scan found.
- When a device doesn't answer, WattBar says why: nothing at that address, a device that refuses the connection (local access off), or a Huawei dongle in restricted mode. Then it shows that brand's steps to switch local access on. `wattbar devices check 192.168.1.50` does the same, to send to whoever helps you.

## 2.7.0 (2026-12-17)

- The panel opens flush under the menu bar, with rounded corners: it's now WattBar's own panel instead of SwiftUI's menu bar window, which left a gap. Escape or a click elsewhere closes it.
- Recording resumes by itself after `brew upgrade`, which unloads the logger: the app starts it again when it was recording before and you didn't stop it.

## 2.6.0 (2026-12-16)

- Huawei power meter (`huawei-meter`, grid) and LUNA2000 battery (`huawei-luna2000`), read through a SUN2000's dongle: add them with the inverter's IP address. Grid power, per-phase power and import/export counters; battery charge level, charging power and counters. Not yet tested on a real installation.
- Watt values use a real minus sign everywhere, e.g. phases "L1 −83 W".

## 2.5.0 (2026-12-16)

- Huawei SUN2000 inverters (`huawei-sun2000`), read locally over Modbus-TCP through the SDongle: power, today's and lifetime yield, DC input and status, with faults as alarms. Not yet tested on a real inverter; not found by the network scan yet, so add it by IP address (`host` or `host:6607`).
- Modbus requests go through Apple's `/usr/bin/nc`, which macOS Local Network privacy lets through, like `curl`.

## 2.4.0 (2026-12-16)

- Ready-made app: `brew install --cask crispclean/wattbar/wattbar` installs WattBar.app in Applications and the `wattbar` command, for Apple silicon and Intel. No Xcode needed.
- The `wattbar` command ships inside the app (Contents/Helpers); the app starts the logger with it.
- Bundle identifier `io.github.crispclean.wattbar` (was `local.wattbar.app`): tick *Open at login* again after updating.
- `scripts/release.sh` builds, signs and publishes a release and updates the cask.

## 2.3.0 (2026-12-16)

- Install with Homebrew: `brew install crispclean/wattbar/wattbar`.
- The app and `wattbar service install` find the command in Homebrew's bin too, and the logger keeps working after `brew upgrade`.
- `scripts/bundle-app.sh` packages WattBar.app, for install.sh and the formula.
- README screenshot of the dark panel; snapshot mode draws menus and the switch without placeholders.

## 2.2.0 (2026-12-16)

- Quarter-hour card in place of Solar today: the current quarter-hour average against this month's peak, which sets the Belgian capacity tariff. It turns orange near the peak and red above it.
- The Solar card shows today's kWh; the panel split moved to the inverter's "…" menu.
- The Grid card shows a minus sign when exporting, like the menu bar; the House card says "All from solar" then.
- The headline reads "self-sufficient today", without the low/good/excellent verdict.
- `wattbar day` shows hours as 08:00 instead of 08:0.
- The panel is always dark, warmed at the top while the panels produce, like a system monitor.

## 2.1.0 (2026-12-16)

- The menu bar panel uses cards, like a system monitor: a headline figure, device chips, cards for solar, house, grid and today's solar, a compact device list with details in its "…" menu, and a footer with buttons.
- The House card shows where its power comes from: a solar and grid split bar, and "31 W solar + 92 W grid".
- One chart card switches between today and the last 7 days, with totals under it for that period and each day's total above its bar.
- Settings menu with *Open at login* and the menu bar layout: values side by side (default) or stacked.
- App icon.
- `wattbar version`, and the version in the app's Settings menu.

## 2.0.0 (2026-12-15)

- Renamed from ez1-monitor to WattBar and rewritten in Swift, independent of device brand: devices have a role (solar, grid or battery) and a driver for their local API.
- Devices window with network scan, add, rename and remove.
- The Python `ez1` command is replaced by `wattbar`; config and history are imported on install.

## 1.1.0

- HomeWizard P1 Meter: grid import and export, and house consumption.

## 1.0.0

- APsystems EZ1 local monitor: command, history logger and menu bar app.
