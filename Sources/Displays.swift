import CoreGraphics
import Foundation

struct DisplayMode {
    let index: Int32
    let width: Int
    let height: Int
    let refresh: Int
    let scaled: Bool
    var isWide: Bool { width * 2 > height * 5 }
}

/// A rendszer teljes felbontáslistája. A nyilvános API elrejti a nagyítás nélküli
/// széles módot, ezért ugyanazt a táblát olvassuk, amit a Rendszerbeállítások.
enum Displays {
    private typealias CountFn = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias DescribeFn = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer, Int32) -> Int32
    private typealias ConfigureFn = @convention(c) (OpaquePointer?, UInt32, Int32) -> Int32

    private static let recordSize = 212
    static let virtualVendor: UInt32 = 0x4454

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    static var builtin: CGDirectDisplayID? { online().first { CGDisplayIsBuiltin($0) != 0 } }

    static var externals: [CGDirectDisplayID] {
        online().filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != virtualVendor }
    }

    static func modes(_ display: CGDirectDisplayID) -> [DisplayMode] {
        guard let count = symbol("CGSGetNumberOfDisplayModes", as: CountFn.self),
              let describe = symbol("CGSGetDisplayModeDescriptionOfLength", as: DescribeFn.self) else { return [] }
        var n: Int32 = 0
        _ = count(display, &n)
        guard n > 0 else { return [] }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: recordSize, alignment: 8)
        defer { buffer.deallocate() }
        return (0..<n).compactMap { (i: Int32) -> DisplayMode? in
            memset(buffer, 0, recordSize)
            _ = describe(display, i, buffer, Int32(recordSize))
            let width = Int(buffer.load(fromByteOffset: 8, as: UInt32.self))
            guard width > 0 else { return nil }
            return DisplayMode(index: i,
                               width: width,
                               height: Int(buffer.load(fromByteOffset: 12, as: UInt32.self)),
                               refresh: Int(buffer.load(fromByteOffset: 190, as: UInt16.self)),
                               scaled: buffer.load(fromByteOffset: 208, as: Float.self) > 1.5)
        }
    }

    /// Az a külső kijelző, amely a két monitort egy széles képként kínálja.
    static func wideTarget() -> (display: CGDirectDisplayID, mode: DisplayMode)? {
        for d in externals {
            let wide = modes(d).filter { $0.isWide && !$0.scaled && $0.height > 0 }
            if let best = wide.max(by: { ($0.width, $0.refresh) < ($1.width, $1.refresh) }) { return (d, best) }
        }
        return nil
    }

    static func apply(_ mode: DisplayMode, to display: CGDirectDisplayID) throws {
        guard let configure = symbol("CGSConfigureDisplayMode", as: ConfigureFn.self) else {
            throw AppError("Ez a macOS-verzió nem engedi a széles mód kiválasztását.")
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { throw AppError("A kijelzők most nem állíthatók.") }
        _ = configure(config, display, mode.index)
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            throw AppError("A macOS nem fogadta el a széles módot.")
        }
    }

    static func isActive(_ mode: DisplayMode, on display: CGDirectDisplayID) -> Bool {
        let b = CGDisplayBounds(display)
        return Int(b.width) == mode.width && Int(b.height) == mode.height
    }
}
