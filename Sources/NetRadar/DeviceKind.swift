import Foundation

// MARK: - Eszköztípus (ikon + felismerés)

enum DeviceKind: String, Codable, CaseIterable, Identifiable {
    // Hálózat
    case router, accessPoint, networkSwitch, nas
    // Számítógép és mobil
    case phone, tablet, laptop, desktop, watch, headphones, eReader
    // Szórakozás
    case tv, mediaStick, speaker, console, projector
    // Világítás és energia
    case bulb, ledStrip, lamp, lightSwitch, plug, evCharger, solar
    // Klíma és levegő
    case thermometer, thermostat, fan, airConditioner, heater, airPurifier, humidifier
    // Biztonság
    case camera, doorbell, lock, alarm, smokeDetector, garage
    // Háztartás
    case vacuum, washer, dishwasher, fridge, oven, coffee, sprinkler, blinds
    // Háziállat
    case petFeeder, petFountain, aquarium
    // Egyéb
    case hub, iot, printer, car, unknown

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .router: return "wifi.router.fill"
        case .accessPoint: return "antenna.radiowaves.left.and.right"
        case .networkSwitch: return "network"
        case .nas: return "externaldrive.fill"
        case .phone: return "iphone"
        case .tablet: return "ipad.landscape"
        case .laptop: return "laptopcomputer"
        case .desktop: return "desktopcomputer"
        case .watch: return "applewatch"
        case .headphones: return "headphones"
        case .eReader: return "book.closed.fill"
        case .tv: return "tv.fill"
        case .mediaStick: return "mediastick"
        case .speaker: return "hifispeaker.fill"
        case .console: return "gamecontroller.fill"
        case .projector: return "play.tv.fill"
        case .bulb: return "lightbulb.fill"
        case .ledStrip: return "light.strip.2.fill"
        case .lamp: return "lamp.floor.fill"
        case .lightSwitch: return "lightswitch.on.fill"
        case .plug: return "powerplug.fill"
        case .evCharger: return "ev.charger.fill"
        case .solar: return "sun.max.fill"
        case .thermometer: return "thermometer.medium"
        case .thermostat: return "thermometer.sun.fill"
        case .fan: return "fan.fill"
        case .airConditioner: return "air.conditioner.horizontal.fill"
        case .heater: return "heater.vertical.fill"
        case .airPurifier: return "air.purifier.fill"
        case .humidifier: return "humidifier.fill"
        case .camera: return "video.fill"
        case .doorbell: return "video.doorbell.fill"
        case .lock: return "lock.fill"
        case .alarm: return "bell.fill"
        case .smokeDetector: return "smoke.fill"
        case .garage: return "door.garage.closed"
        case .vacuum: return "robotic.vacuum.fill"
        case .washer: return "washer.fill"
        case .dishwasher: return "dishwasher.fill"
        case .fridge: return "refrigerator.fill"
        case .oven: return "oven.fill"
        case .coffee: return "cup.and.saucer.fill"
        case .sprinkler: return "sprinkler.and.droplets.fill"
        case .blinds: return "blinds.vertical.closed"
        case .petFeeder: return "pawprint.fill"
        case .petFountain: return "drop.fill"
        case .aquarium: return "fish.fill"
        case .hub: return "house.fill"
        case .iot: return "sensor.fill"
        case .printer: return "printer.fill"
        case .car: return "car.fill"
        case .unknown: return "questionmark"
        }
    }

    var label: String {
        switch self {
        case .router: return tr("Router")
        case .accessPoint: return tr("Access point / repeater")
        case .networkSwitch: return tr("Switch")
        case .nas: return tr("NAS / szerver")
        case .phone: return tr("Telefon")
        case .tablet: return tr("Tablet")
        case .laptop: return tr("Laptop")
        case .desktop: return tr("Számítógép")
        case .watch: return tr("Okosóra")
        case .headphones: return tr("Fejhallgató")
        case .eReader: return tr("E-book olvasó")
        case .tv: return "TV"
        case .mediaStick: return tr("Médialejátszó")
        case .speaker: return tr("Hangszóró")
        case .console: return tr("Játékkonzol")
        case .projector: return tr("Projektor")
        case .bulb: return tr("Okosizzó")
        case .ledStrip: return tr("LED-szalag")
        case .lamp: return tr("Lámpa")
        case .lightSwitch: return tr("Villanykapcsoló")
        case .plug: return tr("Okoskonnektor")
        case .evCharger: return tr("Autótöltő")
        case .solar: return tr("Napelem / inverter")
        case .thermometer: return tr("Hőmérő / páratartalom")
        case .thermostat: return tr("Termosztát")
        case .fan: return tr("Ventilátor")
        case .airConditioner: return tr("Klíma")
        case .heater: return tr("Fűtés / radiátor")
        case .airPurifier: return tr("Légtisztító")
        case .humidifier: return tr("Párásító")
        case .camera: return tr("Kamera")
        case .doorbell: return tr("Kapucsengő")
        case .lock: return tr("Okoszár")
        case .alarm: return tr("Riasztó")
        case .smokeDetector: return tr("Füstérzékelő")
        case .garage: return tr("Garázskapu")
        case .vacuum: return tr("Robotporszívó")
        case .washer: return tr("Mosógép")
        case .dishwasher: return tr("Mosogatógép")
        case .fridge: return tr("Hűtő")
        case .oven: return tr("Sütő")
        case .coffee: return tr("Kávéfőző")
        case .sprinkler: return tr("Öntözés")
        case .blinds: return tr("Redőny / függöny")
        case .petFeeder: return tr("Állateledel-adagoló")
        case .petFountain: return tr("Itatókút")
        case .aquarium: return tr("Akvárium")
        case .hub: return tr("Okosotthon központ")
        case .iot: return tr("Okoseszköz / szenzor")
        case .printer: return tr("Nyomtató")
        case .car: return tr("Autó")
        case .unknown: return tr("Ismeretlen")
        }
    }

    /// Csoportok a választóhoz.
    static let groups: [(title: String, kinds: [DeviceKind])] = [
        (tr("Hálózat"), [.router, .accessPoint, .networkSwitch, .nas]),
        (tr("Számítógép és mobil"), [.phone, .tablet, .laptop, .desktop, .watch, .headphones, .eReader]),
        (tr("Szórakozás"), [.tv, .mediaStick, .speaker, .console, .projector]),
        (tr("Világítás és energia"), [.bulb, .ledStrip, .lamp, .lightSwitch, .plug, .evCharger, .solar]),
        (tr("Klíma és levegő"), [.thermometer, .thermostat, .fan, .airConditioner, .heater, .airPurifier, .humidifier]),
        (tr("Biztonság"), [.camera, .doorbell, .lock, .alarm, .smokeDetector, .garage]),
        (tr("Háztartás"), [.vacuum, .washer, .dishwasher, .fridge, .oven, .coffee, .sprinkler, .blinds]),
        (tr("Háziállat"), [.petFeeder, .petFountain, .aquarium]),
        (tr("Egyéb"), [.hub, .iot, .printer, .car, .unknown]),
    ]

    /// Kulcsszavak (kisbetűvel) a névben, hosztnévben vagy gyártóban. Sorrend számít: a pontosabb előbb.
    private static let rules: [(DeviceKind, [String])] = [
        (.petFeeder, ["feeder", "etető", "eteto", "adagoló", "petkit", "petlibro", "catlink", "macska", "cica", "kutya"]),
        (.petFountain, ["fountain", "itató", "itato", "waterer"]),
        (.aquarium, ["aquarium", "akvárium", "akvarium"]),
        (.vacuum, ["vacuum", "porszívó", "porszivo", "roborock", "dreame", "roomba", "irobot", "ecovacs", "deebot", "viomi", "roidmi", "rvc"]),
        (.doorbell, ["doorbell", "csengő", "csengo", "ring-"]),
        (.smokeDetector, ["smoke", "füst", "fust", "nest protect"]),
        (.lock, ["lock", "zár", "nuki", "yale"]),
        (.garage, ["garage", "garázs", "garazs", "kapu"]),
        (.alarm, ["alarm", "riasztó", "riaszto", "siren", "ajax"]),
        (.camera, ["camera", "kamera", "cam-", "-cam", "ipcam", "ipc", "hikvision", "dahua", "reolink", "ezviz", "imou", "tapo c", "wyze", "g100", "g3 hub", "blink"]),
        (.bulb, ["bulb", "izzó", "izzo", "égő", "yeelight", "lifx", "wiz", "hue", "lumi light"]),
        (.ledStrip, ["strip", "szalag", "backlight", "led-", "ledstrip", "lightstrip", "wled", "intellirocks", "govee"]),
        (.bulb, ["light"]),
        (.lamp, ["lamp", "lámpa", "lampa"]),
        (.lightSwitch, ["switch-", "kapcsoló", "kapcsolo", "dimmer", "shelly1", "shelly 1", "sonoff"]),
        (.plug, ["plug", "konnektor", "socket", "outlet", "aljzat", "tapo p", "hs1", "kp1", "shellyplug", "mini smart"]),
        (.evCharger, ["charger", "wallbox", "zappi", "töltő", "tolto", "easee"]),
        (.solar, ["inverter", "solar", "napelem", "fronius", "huawei sun", "growatt", "solax", "goodwe"]),
        (.thermostat, ["thermostat", "termosztát", "termosztat", "netatmo", "tado", "ecobee"]),
        (.thermometer, ["thermo", "hőmérő", "homero", "temp", "humid", "pára", "weather", "időjárás", "idojaras", "sensor-ht", "lywsd", "switchbot meter"]),
        (.airConditioner, ["klíma", "klima", "aircon", "air-con", "daikin", "gree", "midea", "panasonic ac", "hvac"]),
        (.heater, ["heater", "fűtés", "futes", "radiátor", "radiator", "kazán", "kazan", "boiler", "bojler"]),
        (.airPurifier, ["purifier", "légtisztító", "legtisztito", "air purif", "zhimi", "blueair"]),
        (.humidifier, ["humidifier", "párásító", "parasito", "dehumid", "páramentesítő"]),
        (.fan, ["fan", "ventil", "dyson", "dmaker"]),
        (.washer, ["washer", "mosógép", "mosogep", "washing", "szárító", "szarito", "dryer"]),
        (.dishwasher, ["dishwasher", "mosogató", "mosogato"]),
        (.fridge, ["fridge", "hűtő", "huto", "refrigerator"]),
        (.oven, ["oven", "sütő", "suto", "airfryer", "fryer"]),
        (.coffee, ["coffee", "kávé", "kave", "espresso", "nespresso", "delonghi", "de'longhi"]),
        (.sprinkler, ["sprinkler", "öntöző", "ontozo", "rachio", "gardena", "irrigation"]),
        (.blinds, ["blind", "redőny", "redony", "függöny", "fuggony", "curtain", "shade", "roller"]),
        (.eReader, ["kindle", "kobo", "pocketbook", "ebook"]),
        (.headphones, ["airpods", "headphone", "fülhallgató", "fejhallgató", "buds"]),
        (.watch, ["watch", "óra"]),
        (.phone, ["iphone", "android", "galaxy", "pixel", "redmi", "phone", "oneplus", "poco", "telefon", "xiaomi-1", "oppo", "vivo", "realme"]),
        (.tablet, ["ipad", "tablet", "tab-", "galaxy tab"]),
        (.laptop, ["macbook", "laptop", "thinkpad", "notebook", "xps", "zenbook", "surface"]),
        (.desktop, ["imac", "mac-mini", "macmini", "mac mini", "mac studio", "desktop", " pc", "pc ", "-pc", "workstation", "gaming"]),
        (.mediaStick, ["chromecast", "fire stick", "firetv", "fire tv", "roku", "shield", "mi box", "mibox", "android tv box", "apple-tv", "appletv", "apple tv"]),
        (.tv, ["tv", "bravia", "webos", "tizen", "qled", "oled", "lg c", "philips tv"]),
        (.projector, ["projector", "projektor", "beamer", "epson ef"]),
        (.speaker, ["homepod", "sonos", "echo", "alexa", "speaker", "hangszóró", "bose", "jbl", "nest audio", "nest mini", "google home", "marshall"]),
        (.console, ["playstation", "xbox", "nintendo", "ps5", "ps4", "switch-oled", "steam deck", "sony interactive"]),
        (.printer, ["printer", "nyomtató", "nyomtato", "epson", "canon", "brother", "hewlett", "laserjet", "officejet", "deskjet"]),
        (.car, ["tesla", "mustang", "ford", "bmw", "volkswagen", "audi", "skoda", "autó", "car-"]),
        (.nas, ["nas", "synology", "diskstation", "qnap", "unraid", "truenas", "server", "szerver", "raspberry", "pi-hole", "homeassistant", "home-assistant"]),
        (.hub, ["hub", "bridge", "gateway", "központ", "kozpont", "zigbee", "aqara m", "smartthings", "homey"]),
        (.accessPoint, ["repeater", "extender", "access point", "mesh", "deco", "eap", "unifi", "comfast"]),
        (.networkSwitch, ["switch", "tl-sg", "gs1", "gs3"]),
        (.router, ["router", "fritz", "sagemcom", "archer", "openwrt", "mikrotik"]),
        (.iot, ["espressif", "esp_", "esp-", "esp32", "esp8266", "tuya", "shelly", "tasmota", "lwip", "beken", "realtek", "fn-link", "wlan0", "smart", "iot"]),
    ]

    static func guess(_ d: NetworkDevice) -> DeviceKind {
        if d.isGateway { return .router }
        if d.isSelf { return d.connection == .wired ? .desktop : .laptop }
        let s = " " + [d.customName, d.resolvedName, d.vendor].compactMap { $0?.lowercased() }.joined(separator: " ") + " "
        for (kind, words) in rules where words.contains(where: { s.contains($0) }) {
            return kind
        }
        if s.contains("apple") { return .phone }
        return .unknown
    }
}
