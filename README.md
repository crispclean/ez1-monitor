# ez1-monitor

Monitor an **APsystems EZ1** microinverter (EZ1-M, EZ1-H …) locally from your Mac, optionally together with a **HomeWizard P1 Meter** on your digital electricity meter. No cloud, no account, nothing to install beyond what macOS already ships.

- **`ez1`**: a command-line tool for live output, daily history, and control
- **EZ1 Solar**: a menu bar app showing live solar and grid power, with today's production and consumption curve and the last 7 days

With a P1 Meter you also see house consumption, grid import and export, how much of your consumption your own panels cover, and the quarter-hour average and monthly peak used for the Belgian capacity tariff.

![EZ1 Solar menu bar app](docs/menubar.png)

## Requirements

- An EZ1 inverter with **Local Mode** enabled: in the AP EasyPower app, open the inverter in *Direct Connect* → *Settings* → *Local Mode*, turn on *Enable Local Mode*, and set *Enable Level* to *Continuous*. Note its IP address.
- Optional: a HomeWizard P1 Meter with the **local API** switched on (HomeWizard Energy app → *Settings* → *Meters* → your meter → *Local API*). Note its IP address.
- macOS 14 or later. The CLI needs only `python3`; the menu bar app needs Xcode or the Swift toolchain to build.

> While Local Mode is set to *Continuous*, the inverter stops sending data to the APsystems cloud, so the app's history stops updating. `ez1 log` (below) keeps your own history instead.

## The `ez1` command

```sh
git clone https://github.com/crispclean/ez1-monitor.git
cd ez1-monitor
ln -s "$PWD/ez1" ~/.local/bin/ez1        # or anywhere on your PATH
ez1 config host 192.168.1.194            # your inverter's IP
ez1 config p1_host 192.168.1.6           # optional: your HomeWizard P1 Meter's IP
```

Settings live in `~/.config/ez1/config.json` and are shared with the menu bar app. `$EZ1_HOST`, `$EZ1_P1_HOST`, `--host` and `--p1-host` override them.

```
$ ez1
Solar        91 W   (DC1 43 W · DC2 48 W)
Grid       +176 W   importing   (L1 168 W · L2 7 W · L3 0 W)
House       267 W   (solar + grid)
Quarter      56 W   average this quarter-hour · month peak 2.68 kW (06 Dec 09:30)
Meter     681.4 kWh imported · 6.7 kWh exported
Today     0.033 kWh solar   (since inverter start-up)
Lifetime  69.6 kWh solar
Alarms    none
```

| Command | What it does |
|---|---|
| `ez1` | Solar power per input, grid and house power, today's and lifetime energy, alarms |
| `ez1 watch [-i 5]` | Print a line every few seconds |
| `ez1 info` | Firmware, Wi-Fi, power limits |
| `ez1 json` | Everything as JSON, for scripts |
| `ez1 config [key value]` | Show or set `host` and `p1_host` |
| `ez1 max-power [W]` | Show or set the output limit (30–800 W) |
| `ez1 on` / `ez1 off` | Turn power output on or off |

### History

Neither device keeps a history you can read, so `ez1` records a reading from each every minute into a SQLite database (`~/.local/share/ez1/history.db`, or `$EZ1_DB`).

```sh
ez1 service install      # run the logger in the background (launchd), also after login
ez1 service status
```

```
$ ez1 history
date          solar  import  export    used  from solar
Sat 12 Dec     1.71    4.10    0.35    5.46     25 %
Sun 13 Dec     1.49    3.86    0.12    5.23     26 %
```

All in kWh. *used* = solar + import − export; *from solar* is the share of your consumption your own panels covered. Without a P1 Meter, `ez1 history` shows solar energy and peak power per day.

| Command | What it does |
|---|---|
| `ez1 history [-d 14]` | Solar, grid import/export and consumption per day |
| `ez1 day [YYYY-MM-DD]` | Hour by hour for one day |
| `ez1 export > solar.csv` | All readings as CSV |
| `ez1 service uninstall` | Stop the logger (the history stays) |

The logger only records while your Mac is awake and on the same network as the inverter. Daily totals stay correct across sleep: they come from the devices' energy counters, not from adding up readings. To keep logging while plugged in with the display off, turn on *System Settings → Battery → Options → Prevent automatic sleeping on power adapter when the display is off*.

## Menu bar app

```sh
cd EZ1Bar
./install.sh            # builds, installs to ~/Applications/EZ1Bar.app and launches it
```

The app uses the same settings as `ez1 config` (restart it after changing them). It polls the inverter and P1 Meter every 10 seconds and reads the charts from the logger's database, so install the logger too. Tick *Open at login* in the popover to start it automatically.

The menu bar shows solar power and, with a P1 Meter, net grid power: `166 W` when you're importing, `−40 W` (with a minus) when you're exporting.

## How it works

With Local Mode on, the EZ1 serves a small JSON API over plain HTTP on port 8050:

| Endpoint | Returns |
|---|---|
| `/getOutputData` | `p1`, `p2`: watts per DC input · `e1`, `e2`: kWh since start-up · `te1`, `te2`: lifetime kWh |
| `/getDeviceInfo` | device ID, firmware, Wi-Fi SSID, IP, min/max power |
| `/getAlarm` | `og` off-grid · `isce1`/`isce2` DC input short circuit · `oe` output fault (`"1"` = active) |
| `/getOnOff`, `/setOnOff?status=0\|1` | output state (`0` = on, `1` = off) |
| `/getMaxPower`, `/setMaxPower?p=W` | output limit |

```sh
curl http://192.168.1.194:8050/getOutputData
```

The HomeWizard P1 Meter's [local API](https://api-documentation.homewizard.com/) v1 serves `/api/v1/data` over plain HTTP once enabled in its app: net power (`active_power_w`, negative when exporting) and per phase, meter totals (`total_power_import_kwh`, `total_power_export_kwh`), and in Belgium the quarter-hour average (`active_power_average_w`) and monthly peak (`montly_power_peak_w`, spelled that way by the API).

Requests go through `/usr/bin/curl` rather than Python's or Swift's HTTP client. macOS Local Network privacy blocks background (launchd) processes and ad-hoc signed apps from reaching LAN devices, but Apple's own `curl` is allowed through.

**Security:** neither API has authentication, so anyone on your network can read them, and switch the inverter off. Don't port-forward 8050 to the internet. To reach it remotely, use a VPN into your home network.

## Disclaimer

Not affiliated with or endorsed by APsystems or HomeWizard. Tested with an EZ1-M on firmware EZ1 1.12.3 and a P1 Meter (HWE-P1) on firmware 6.05 with a three-phase Belgian meter. Use the control commands (`on`, `off`, `max-power`) at your own risk.

## License

MIT
