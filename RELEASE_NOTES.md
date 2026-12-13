## What's new

- **Nearby Wi-Fi and channel advice**: NetRadar scans the networks around you with the Mac's Wi-Fi card, shows how crowded each channel is, and suggests a better channel for each band of your router. One click opens the Wi-Fi editor with the suggested channel (you still confirm before anything is saved). Location access lets macOS show the network names; it works without it too.
- **Mesh status**: Xiaomi Mesh nodes appear on the Wi-Fi card and on the topology, with backhaul and device count (read-only).
- **Wired link speed**: this Mac's Ethernet speed (100 Mbit/s, 1 Gbit/s, …) on the Wi-Fi card and in the device details, with a warning for a slow link; LAN port tooltips show the router port's maximum speed.
- MCP: new `scan_wifi_neighbors` tool; `get_wifi` now includes LAN ports with max speed and mesh nodes; `get_overview` includes this Mac's link speed.
- English texts: correct singular/plural ("1 device", "13 devices").

**Újdonságok:** szomszédos WiFi-k és csatornaajánlás (egy kattintással a WiFi szerkesztőbe, megerősítéssel); mesh állapot a WiFi kártyán és a topológián; a Mac kábeles sebessége (100 Mbit/s / 1 Gbit/s) figyelmeztetéssel, ha lassú; új MCP eszköz: `scan_wifi_neighbors`.

## Install

1. Download `NetRadar-x.y.zip` below and unzip it.
2. Move `NetRadar.app` to your Applications folder.

Requires macOS 14 Sonoma or later. Universal app: runs on Apple Silicon and Intel Macs.

## ⚠️ First launch: the app is not signed by Apple

NetRadar is signed only locally (ad-hoc). It does **not** have an Apple Developer ID certificate and is **not notarized** by Apple. This is why macOS blocks it the first time you open it, with a message like *"Apple could not verify NetRadar is free of malware"*.

To open it anyway:

1. Try to open NetRadar once, then click **Done** (or **OK**) on the warning.
2. Open **System Settings › Privacy & Security**.
3. Scroll down to the message about NetRadar and click **Open Anyway**.
4. Confirm with your password or Touch ID, then click **Open**.

You only have to do this once. If you'd rather not, you can build the app yourself from the source code with `./build.sh` (see the README).

On the first scan macOS also asks for **Local Network** access. Allow it, otherwise MAC addresses can't be shown.

---

## Magyarul

Töltsd le lent a `NetRadar-x.y.zip` fájlt, csomagold ki, és tedd a `NetRadar.app`-ot az Alkalmazások mappába. macOS 14 vagy újabb kell, Apple Silicon és Intel Macen is fut.

**Első indítás:** az app nincs Apple fejlesztői tanúsítvánnyal (Developer ID) aláírva, és az Apple nem hitelesítette (notarization), ezért a macOS első indításkor letiltja. Ilyenkor:

1. Próbáld megnyitni egyszer, majd zárd be a figyelmeztetést.
2. Nyisd meg a **Rendszerbeállítások › Adatvédelem és biztonság** oldalt.
3. Görgess le a NetRadarról szóló üzenetig, és kattints a megnyitás gombra (angolul **Open Anyway**).
4. Erősítsd meg a jelszavaddal vagy Touch ID-val.

Ezt csak egyszer kell megtenni. Az első szkenneléskor a macOS a **helyi hálózat** elérését is kéri: engedélyezd, különben a MAC-címek nem látszanak.
