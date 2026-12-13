<p align="center"><img src="Icon/icon_1024.png" width="128" alt="NetRadar icon"></p>

# NetRadar

A native macOS dashboard for your home network: it discovers every device, draws the network as a map or a tree, and, on Xiaomi / MiWiFi-based routers (for example the Magenta 5G Box), it talks to the router's local web API to show Wi-Fi bands, 5G signal, traffic and router settings.

The UI is available in **English** and **Hungarian** (*magyar*).

![Network map](docs/screenshots/map.png)

| Topology | Device list |
|---|---|
| ![Topology](docs/screenshots/topology.png) | ![Device list](docs/screenshots/list.png) |

| Nearby Wi-Fi and channel advice | Internet and 5G history |
|---|---|
| ![Nearby Wi-Fi and channel advice](docs/screenshots/wifi.png) | ![Internet and 5G history](docs/screenshots/history.png) |

<sub>IP addresses, MAC addresses, network names and personal names are masked in the screenshots.</sub>

## Features

**Network discovery (any router)**
- Ping sweep + ARP table + mDNS / NetBIOS / DNS name resolution
- Manufacturer lookup from the public IEEE OUI list, private (randomized) MAC detection
- Device type icons with automatic guessing, custom names and types
- Map, topology tree and sortable list views; CSV export
- Add your own switches, access points and repeaters and drag devices onto them

**Xiaomi / MiWiFi routers (optional, needs the router admin password)**
- Which device is on which band (2.4 / 5 / 6 GHz, guest, wired), live per-device traffic
- 5G / 4G signal (RSRP, RSRQ, SINR, bands, carrier aggregation)
- Wi-Fi settings with QR codes, and editing with a confirmation step
- **Nearby Wi-Fi and channel advice**: scans the networks around you with the Mac's Wi-Fi card, shows how crowded each channel is and suggests a better channel per band; one click opens the Wi-Fi editor with it
- **Channel change alerts**: a notification and a 90-day log when the router changes channel on its own, for example after detecting radar on a DFS channel
- Xiaomi Mesh status: mesh nodes on the Wi-Fi card and the topology, with backhaul and device count
- LAN port status with the port's maximum speed
- Fixed IPs (DHCP reservations), port forwarding, UPnP, DMZ, QoS
- Firmware update check, system log download, router restart
- SMS inbox on the router's SIM, data plan monitoring

**Monitoring**
- Internet monitor: pings 1.1.1.1 / 8.8.8.8 / the router every 5 s, records outages and latency
- 5G signal history with cell-change markers (1 hour – 7 days)
- **Signal finder**: a variometer-style tool for placing the 5G router. It polls the signal and beeps higher and faster at a better spot, hums low at a worse one

**Everyday**
- Menu bar icon with 5G/4G signal bars and live download speed; click it for signal details, traffic and devices online. NetRadar keeps running in the menu bar when you close the window (can be turned off)
- Notification when a device joins your network for the first time
- Open at login
- This Mac's wired link speed (100 Mbit/s, 1 Gbit/s, …) with a warning when the link is slow
- Update checker: tells you when a new version is published on GitHub (can be turned off)

**AI assistant access (MCP server, optional)**
- Built-in [Model Context Protocol](https://modelcontextprotocol.io) server, so Claude or another AI assistant can read NetRadar's live data: devices, 5G signal, Wi-Fi, router config, traffic, data plan and internet history
- Read-only: it cannot change router settings and never returns passwords. SMS messages only if you allow it
- Listens on `127.0.0.1` only and needs a bearer token

## Download

Get the `NetRadar-x.y.zip` file from the [latest release](https://github.com/pateska/netradar-macos/releases/latest), unzip it and move `NetRadar.app` to Applications. It runs on Apple Silicon and Intel Macs with macOS 14 or later.

**First launch:** NetRadar is not signed with an Apple Developer ID certificate or notarized by Apple, so macOS blocks it the first time ("Apple could not verify…"). To open it anyway:

1. Try to open the app once, then close the warning.
2. Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to the NetRadar message.
3. Confirm with your password or Touch ID.

You only have to do this once. If you prefer, build it yourself from source instead (see below).

## Requirements

- macOS 14 Sonoma or later
- Swift 5.10+ (Xcode or the Command Line Tools)

## Build

```bash
./build.sh
open NetRadar.app
```

`build.sh` builds a universal release binary, downloads the IEEE OUI list on first run, and assembles an ad-hoc signed `NetRadar.app`.

On first scan macOS asks for **Local Network** access; it is needed to see MAC addresses. The nearby Wi-Fi view asks for **Location** access: macOS only reveals Wi-Fi network names to apps that have it. NetRadar never reads or stores your location, and the channel advice works without it too.

Set the version with `VERSION=1.1 ./build.sh`. Pushing a `v*` tag (for example `v1.1`) makes GitHub Actions build the app and publish a release with the zip; the release text comes from `RELEASE_NOTES.md`.

## MCP server (Claude and other AI assistants)

Turn it on in NetRadar › Settings › **MCP server**. The card has buttons that copy the exact setup for you.

**Claude Code** (HTTP):

```bash
claude mcp add --transport http --scope user netradar http://127.0.0.1:47615/mcp --header "Authorization: Bearer <token>"
```

**Claude Desktop** (stdio): add this to `claude_desktop_config.json` under `mcpServers`. The NetRadar binary then acts as a bridge to the running app, and starts the app if it is not running:

```json
"netradar": {
  "command": "/Applications/NetRadar.app/Contents/MacOS/NetRadar",
  "args": ["--mcp"]
}
```

Tools: `get_overview`, `list_devices`, `get_device`, `get_mobile_signal`, `get_wifi`, `get_router`, `get_traffic`, `get_history`, `get_data_plan`, `list_sms` (only if allowed), `scan_wifi_neighbors`, `scan_now`. All are read-only; `scan_now` runs a normal network scan and `scan_wifi_neighbors` a Wi-Fi scan with the Mac's own Wi-Fi card.

## Privacy and safety

- Everything runs locally. The app talks only to devices on your LAN, to 1.1.1.1 / 8.8.8.8 for the internet monitor, and to the IEEE website when you update the manufacturer list, and to the GitHub API (api.github.com) about twice a day to check for a new version, if that is turned on.
- The nearby Wi-Fi scan uses only the Mac's own Wi-Fi card and does not contact the router. Location access, if you grant it, is used only so macOS shows network names.
- The router password is stored in the macOS Keychain; only the router's salted hash is sent to the router.
- Every action that changes the router (Wi-Fi, fixed IP, port forwarding, UPnP, DMZ, QoS, restart, SMS) asks for confirmation first and explains what will happen.
- The MCP server is off by default. When on, it accepts connections only from this Mac (127.0.0.1) with a random token, rejects requests from web pages (Host / Origin check), and has no tool that changes the router. Data you ask an AI assistant about is sent to that assistant's provider.
- History is stored in `~/Library/Application Support/NetRadar/` and pruned after 30 days.

## Router compatibility

Router features were developed against a Magenta 5G Box (Xiaomi 5G CPE, firmware 3.0.x). Other Xiaomi / MiWiFi routers use the same API family, but endpoints differ between models and firmware versions, so some cards may stay empty. Device discovery works with any router.

This project is not affiliated with Xiaomi or Deutsche Telekom.

## Code structure

| File | Purpose |
|---|---|
| `ScanEngine.swift` | Discovery and router polling |
| `RouterClient.swift` | Xiaomi router login and API calls |
| `RouterAdmin.swift` | Fixed IP, port forwarding, UPnP, DMZ, QoS, system tab |
| `NetHistory.swift`, `HistoryView.swift` | Internet monitor and history charts |
| `SignalVario.swift` | Signal finder with audio feedback |
| `MCPServer.swift` | MCP server (HTTP on 127.0.0.1), tools, stdio bridge (`--mcp`) |
| `Extras.swift` | Menu bar icon, new-device notifications, open at login, update checker |
| `WifiAnalyzer.swift` | Nearby Wi-Fi scan, channel interference scoring and advice |
| `Mesh.swift` | Xiaomi Mesh node status |
| `ChannelWatch.swift` | Router channel change (radar / DFS) log and alerts |
| `Localization.swift`, `Strings_en.swift` | Language switch and English strings |

Source strings are Hungarian and serve as translation keys. `tr("…")` returns the English text from `Strings_en.swift` when the app runs in English. In English texts `{s}` marks a plural ending that is dropped after the number 1 (`"%@ device{s}"`).

---

## Magyarul

A NetRadar egy macOS-alkalmazás az otthoni hálózat áttekintéséhez. Felderíti az eszközöket, és térképen vagy fában mutatja őket. Xiaomi / MiWiFi alapú routereknél (például Magenta 5G Box) ezeket is kezeli:
- WiFi és 5G jel
- fix IP, porttovábbítás, UPnP, DMZ, QoS
- SMS és adatkeret

Van benne netfigyelő és egy hangjelzéses helykereső is az 5G router elhelyezéséhez. A **szomszédos WiFi-k** nézet a Mac WiFi kártyájával körülnéz, megmutatja, melyik csatorna mennyire zsúfolt, és jobb csatornát javasol a routernek (a váltás a WiFi szerkesztőben, megerősítéssel történik). Értesít, ha a router magától csatornát vált (DFS csatornán ez többnyire radar miatt történik), és 90 napig naplózza ezeket. A WiFi kártyán a Xiaomi Mesh node-ok állapota és a Mac kábeles sebessége (100 Mbit/s / 1 Gbit/s) is látszik. A menüsorban ikon mutatja a jelerősséget és a sebességet, értesít, ha új eszköz csatlakozik, indulhat bejelentkezéskor, és szól, ha új verzió jelent meg (ehhez naponta kétszer a GitHubot kérdezi; kikapcsolható).

Beépített MCP szervere is van (Beállítások › MCP szerver), amivel a Claude vagy más AI-asszisztens olvashatja a NetRadar adatait. Csak olvasni tud, routert nem módosít, jelszót nem lát, SMS-t csak külön engedéllyel; csak erről a Macről, tokennel érhető el.

Letöltés: a [legfrissebb kiadásnál](https://github.com/pateska/netradar-macos/releases/latest) a `NetRadar-x.y.zip`. Az app nincs Apple fejlesztői tanúsítvánnyal aláírva, ezért első indításkor a macOS letiltja. Ilyenkor nyisd meg a Rendszerbeállítások › Adatvédelem és biztonság oldalt, görgess le, és a NetRadarról szóló üzenet mellett kattints a megnyitás gombra (angolul „Open Anyway”). Ezt csak egyszer kell megtenni.

Építés forrásból: `./build.sh`, majd `open NetRadar.app`. A nyelv a Beállítások kártyán váltható.
