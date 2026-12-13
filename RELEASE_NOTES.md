## What's new

- **Channel change alerts**: NetRadar notices when the router changes a Wi-Fi channel on its own, and notifies you. When it leaves a DFS channel it is marked as a likely **radar** event. The history (90 days) is in the nearby Wi-Fi window and in the MCP `get_wifi` tool. Changes you make in NetRadar are not reported. Can be turned off in Settings.
- **Accurate DFS advice**: the channel suggestion now says how long 5 GHz Wi-Fi is off after switching: about 1 minute on DFS channels, up to 10 minutes when the channel block includes the weather radar band (channels 120–128).

**Újdonságok:** értesítés és napló, ha a router magától csatornát vált (DFS csatornáról valószínűleg radar miatt), a szomszédos WiFi ablakban és MCP-n is; a DFS javaslat pontosan kiírja a várakozást (kb. 1 perc, az időjárási radar sávjában akár 10 perc).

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
