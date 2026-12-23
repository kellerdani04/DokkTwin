import Foundation
import IOKit

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct HubStatus: Sendable {
    var firmware = "?"
    var chip = "?"
    var mode: UInt8 = 0xFF
    var monitors = 0
    var edidValid = false
    var config: [UInt8] = []

    /// A memóriakiosztás csak akkor számít felismertnek, ha a chip memóriájában
    /// ott a monitor hibátlan EDID-je, és az üzemmód bájtja is értelmes.
    var recognized: Bool { edidValid && (mode & 0x0F == 2 || mode & 0x0F == 3) }

    var report: String {
        let cfg = config.map { String(format: "%02X", $0) }.joined(separator: " ")
        let name = mode & 0x0F == 2 ? "osztott" : mode & 0x0F == 3 ? "tükrözés (gyári)" : "ismeretlen"
        return """
        Videochip: \(chip)
        Chip firmware: \(firmware)
        Üzemmód: 0x\(String(format: "%02X", mode)) – \(name)
        Monitorok a dokkolón: \(monitors)
        EDID a chip memóriájában: \(edidValid ? "rendben" : "nem található")
        Konfiguráció: \(cfg)
        Felismert memóriakiosztás: \(recognized ? "igen" : "NEM")
        """
    }
}

/// A dokkoló Synaptics MST-chipje a DisplayPort AUX-csatornán át.
/// Egyetlen írható memóriacím van: az üzemmód bájtja (RAM, áramtalanításkor törlődik).
/// Flash- vagy firmware-írás szándékosan nincs a programban.
final class HubLink {
    private typealias CreateFn = @convention(c) (UnsafeRawPointer?, UInt32) -> UnsafeMutableRawPointer?
    private typealias TransferFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32

    private struct API {
        let create: CreateFn
        let read: TransferFn
        let write: TransferFn

        static func load() -> API? {
            guard let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
                  let c = dlsym(lib, "IODPDeviceCreateWithService"),
                  let r = dlsym(lib, "IODPDeviceReadDPCD"),
                  let w = dlsym(lib, "IODPDeviceWriteDPCD") else { return nil }
            return API(create: unsafeBitCast(c, to: CreateFn.self),
                       read: unsafeBitCast(r, to: TransferFn.self),
                       write: unsafeBitCast(w, to: TransferFn.self))
        }
    }

    private static let modeAddress: UInt32 = 0x1740
    private static let edidAddress: UInt32 = 0x1600
    private static let configAddress: UInt32 = 0x1700
    private static let monitorCountAddress: UInt32 = 0x1821

    private let api: API
    private let device: UnsafeMutableRawPointer
    private var ident: [UInt8] = []

    private init(api: API, device: UnsafeMutableRawPointer) {
        self.api = api
        self.device = device
    }

    deinit { Unmanaged<AnyObject>.fromOpaque(device).release() }

    // MARK: Nyilvános műveletek

    static func status() throws -> HubStatus {
        try withRemoteControl { try $0.readStatus() }
    }

    static func setSplit(_ split: Bool) throws {
        try withRemoteControl { hub in
            let before = try hub.readStatus()
            guard before.recognized else {
                throw AppError("A dokkoló chipjének memóriakiosztása ismeretlen, ezért a program nem ír bele semmit.\n\n" + before.report)
            }
            let value = (before.mode & 0xF0) | (split ? 2 : 3)
            guard value != before.mode else { return }
            try hub.writeMode(value)
            let after = try hub.readMemory(modeAddress, 1)[0]
            guard after == value else { throw AppError("A dokkoló nem vette át az új üzemmódot.") }
        }
    }

    // MARK: Kapcsolat

    private static func withRemoteControl<T>(_ body: (HubLink) throws -> T) throws -> T {
        let hub = try find()
        try hub.enable()
        defer { try? hub.command(0x02) }
        return try body(hub)
    }

    private static func find() throws -> HubLink {
        guard let api = API.load() else {
            throw AppError("Ez a macOS-verzió nem adja a szükséges DisplayPort-hozzáférést.")
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPDPDeviceProxy"), &iterator) == KERN_SUCCESS else {
            throw AppError("Nem találok DisplayPort-kapcsolatot.")
        }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let device = api.create(nil, service) else { continue }
            let hub = HubLink(api: api, device: device)
            if let id = try? hub.dpcdRead(0x500, 16), id.starts(with: [0x90, 0xCC, 0x24]) {
                hub.ident = id
                return hub
            }
        }
        throw AppError("Nem találom a dokkoló videochipjét. Csatlakoztasd a dokkolót, és legyen rajta bekapcsolt monitor.")
    }

    private func dpcdRead(_ address: UInt32, _ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            var chunk = [UInt8](repeating: 0, count: min(16, count - out.count))
            let size = UInt32(chunk.count)
            let at = address + UInt32(out.count)
            let rc = chunk.withUnsafeMutableBytes { api.read(device, at, $0.baseAddress!, size) }
            guard rc == 0 else { throw AppError(String(format: "DPCD olvasási hiba (0x%X): 0x%08X", at, UInt32(bitPattern: rc))) }
            out += chunk
        }
        return out
    }

    private func dpcdWrite(_ address: UInt32, _ bytes: [UInt8]) throws {
        var copy = bytes
        let size = UInt32(copy.count)
        let rc = copy.withUnsafeMutableBytes { api.write(device, address, $0.baseAddress!, size) }
        guard rc == 0 else { throw AppError(String(format: "DPCD írási hiba (0x%X): 0x%08X", address, UInt32(bitPattern: rc))) }
    }

    // MARK: Synaptics távvezérlő protokoll (a fwupd synaptics-mst leírása szerint)

    private func command(_ code: UInt8) throws {
        try dpcdWrite(0x4B2, [code | 0x80])
        for _ in 0..<60 {
            let state = try dpcdRead(0x4B2, 2)
            if state[0] & 0x80 == 0 {
                guard state[1] == 0 else { throw AppError("A dokkoló elutasította a(z) \(code). parancsot (hibakód: \(state[1])).") }
                return
            }
            usleep(5_000)
        }
        throw AppError("A dokkoló nem válaszolt időben.")
    }

    private func setWindow(offset: UInt32, length: Int) throws {
        try dpcdWrite(0x4BC, Self.littleEndian(offset))
        try dpcdWrite(0x4B8, Self.littleEndian(UInt32(length)))
    }

    private func enable() throws {
        try? command(0x02)
        try dpcdWrite(0x4C0, Array("PRIUS".utf8))
        try setWindow(offset: 0, length: 5)
        try command(0x01)
    }

    private func readMemory(_ address: UInt32, _ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            let n = min(16, count - out.count)
            try setWindow(offset: address + UInt32(out.count), length: n)
            try command(0x31)
            out += try dpcdRead(0x4C0, n)
        }
        return out
    }

    private func writeMode(_ value: UInt8) throws {
        try dpcdWrite(0x4C0, [value])
        try setWindow(offset: Self.modeAddress, length: 1)
        try command(0x21)
    }

    private func readStatus() throws -> HubStatus {
        var s = HubStatus()
        s.chip = "Synaptics " + String(decoding: ident[3..<9].filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
        s.firmware = String(format: "%d.%02d.%03d", ident[10], ident[11], ident[12])
        s.config = try readMemory(Self.configAddress, 16)
        s.mode = try readMemory(Self.modeAddress, 1)[0]
        s.monitors = Int(try readMemory(Self.monitorCountAddress, 1)[0] & 0x0F)
        let edid = try readMemory(Self.edidAddress, 128)
        s.edidValid = edid.starts(with: [0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0]) && edid.reduce(0, &+) == 0
        return s
    }

    private static func littleEndian(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)]
    }
}
