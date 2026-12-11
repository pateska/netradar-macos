## What's new

- **MCP server for AI assistants**: Claude (Code or Desktop) and other MCP clients can read NetRadar's live data: devices, 5G signal, Wi-Fi, router config, traffic, data plan and internet history. Read-only, local only (127.0.0.1) with a token, off by default. Turn it on in Settings › MCP server; the card copies the setup command for you.
- Notification permission is requested at launch, so the first new-device notification is not lost

**Újdonságok:** MCP szerver AI-asszisztensekhez (csak olvasás, csak helyben, tokennel, alapból kikapcsolva); az értesítési engedélyt már induláskor kéri.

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

Töltsd le lent a the `NetRadar-x.y.zip` fájlt, csomagold ki, és tedd a `NetRadar.app`-ot az Alkalmazások mappába. macOS 14 vagy újabb kell, Apple Silicon és Intel Macen is fut.

**Első indítás:** az app nincs Apple fejlesztői tanúsítvánnyal (Developer ID) aláírva, és az Apple nem hitelesítette (notarization), ezért a macOS első indításkor letiltja. Ilyenkor:

1. Próbáld megnyitni egyszer, majd zárd be a figyelmeztetést.
2. Nyisd meg a **Rendszerbeállítások › Adatvédelem és biztonság** oldalt.
3. Görgess le a NetRadarról szóló üzenetig, és kattints a megnyitás gombra (angolul **Open Anyway**).
4. Erősítsd meg a jelszavaddal vagy Touch ID-val.

Ezt csak egyszer kell megtenni. Az első szkenneléskor a macOS a **helyi hálózat** elérését is kéri: engedélyezd, különben a MAC-címek nem látszanak.
