# ez1-monitor

Monitor an **APsystems EZ1** microinverter (EZ1-M, EZ1-H …) locally from your Mac. No cloud, no account, nothing to install beyond what macOS already ships.

- **`ez1`**: a command-line tool for live output, daily history, and control
- **EZ1 Solar**: a menu bar app showing live wattage, with today's power curve and the last 7 days

![EZ1 Solar menu bar app](docs/menubar.png)

## Requirements

- An EZ1 inverter with **Local Mode** enabled: in the AP EasyPower app, open the inverter in *Direct Connect* → *Settings* → *Local Mode*, turn on *Enable Local Mode*, and set *Enable Level* to *Continuous*. Note its IP address.
- macOS 14 or later. The CLI needs only `python3`; the menu bar app needs Xcode or the Swift toolchain to build.

> While Local Mode is set to *Continuous*, the inverter stops sending data to the APsystems cloud, so the app's history stops updating. `ez1 log` (below) keeps your own history instead.

## The `ez1` command

```sh
git clone https://github.com/crispclean/ez1-monitor.git
cd ez1-monitor
ln -s "$PWD/ez1" ~/.local/bin/ez1        # or anywhere on your PATH
export EZ1_HOST=192.168.1.194            # your inverter's IP (add to ~/.zshrc)
```

```
$ ez1
Power        91 W   (DC1 43 W · DC2 48 W)
Today     0.033 kWh   (since inverter start-up)
Lifetime  69.6 kWh
Alarms    none
```

| Command | What it does |
|---|---|
| `ez1` | Current power per input, today's and lifetime energy, alarms |
| `ez1 watch [-i 5]` | Print a line every few seconds |
| `ez1 info` | Firmware, Wi-Fi, power limits |
| `ez1 json` | Everything as JSON, for scripts |
| `ez1 max-power [W]` | Show or set the output limit (30–800 W) |
| `ez1 on` / `ez1 off` | Turn power output on or off |

### History

The inverter keeps no history of its own, so `ez1` records a reading every minute into a SQLite database (`~/.local/share/ez1/history.db`, or `$EZ1_DB`).

```sh
ez1 service install      # run the logger in the background (launchd), also after login
ez1 service status
```

```
$ ez1 history
date          energy    peak
Wed 09 Dec    1.71 kWh   300 W  ████████████████████████
Thu 10 Dec    1.49 kWh   260 W  ████████████████████▌
Fri 11 Dec    1.26 kWh   219 W  █████████████████▌
```

| Command | What it does |
|---|---|
| `ez1 history [-d 14]` | Energy and peak power per day |
| `ez1 day [YYYY-MM-DD]` | Hour by hour for one day |
| `ez1 export > solar.csv` | All readings as CSV |
| `ez1 service uninstall` | Stop the logger (the history stays) |

The logger only records while your Mac is awake and on the same network as the inverter. Daily totals stay correct across sleep: they come from the inverter's lifetime counter, measured from its start-up each morning. To keep logging while plugged in with the display off, turn on *System Settings → Battery → Options → Prevent automatic sleeping on power adapter when the display is off*.

## Menu bar app

```sh
cd EZ1Bar
./install.sh            # builds, installs to ~/Applications/EZ1Bar.app and launches it
defaults write local.ez1.bar host 192.168.1.194   # if your inverter isn't at the default IP
```

It polls the inverter every 10 seconds and reads the charts from the logger's database, so install the logger too. Tick *Open at login* in the popover to start it automatically.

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

Requests go through `/usr/bin/curl` rather than Python's or Swift's HTTP client. macOS Local Network privacy blocks background (launchd) processes and ad-hoc signed apps from reaching LAN devices, but Apple's own `curl` is allowed through.

**Security:** the API has no authentication, so anyone on your network can read the inverter and switch it off. Don't port-forward 8050 to the internet. To reach it remotely, use a VPN into your home network.

## Disclaimer

Not affiliated with or endorsed by APsystems. Tested with an EZ1-M on firmware EZ1 1.12.3. Use the control commands (`on`, `off`, `max-power`) at your own risk.

## License

MIT
