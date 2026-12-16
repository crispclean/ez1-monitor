# Changelog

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
