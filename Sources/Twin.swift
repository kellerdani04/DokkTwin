import AppKit
import CoreMedia
import QuartzCore
import ScreenCaptureKit

/// Két külön asztal: két virtuális monitor képe kerül egymás mellé a széles jelre,
/// amelyet a dokkoló chipje kettévág a két valódi monitorra.
@MainActor
final class TwinController {
    private(set) var running = false
    var onLost: (() -> Void)?
    var swapped = false { didSet { layoutLayers() } }

    private var panels: [CGVirtualDisplay] = []
    private var streams: [SCStream] = []
    private var sinks: [FrameSink] = []
    private var overlay: NSWindow?
    private var layers: [CALayer] = []
    private var physical: CGDirectDisplayID = 0
    private var width = 0
    private var height = 0
    private var pointerTimer: Timer?
    private var observer: NSObjectProtocol?

    func start(on display: CGDirectDisplayID, wide: DisplayMode) async throws {
        guard !running else { return }
        physical = display
        width = wide.width / 2
        height = wide.height
        do {
            panels = [try makePanel("Dokk – bal", 1), try makePanel("Dokk – jobb", 2)]
            let ids = panels.map(\.displayID)
            try await wait("a virtuális monitorok megjelenésére", 6) { Set(ids).isSubset(of: Set(Displays.online())) }
            try await moveWindows(to: ids[0])
            if !Displays.isActive(wide, on: physical) { try Displays.apply(wide, to: physical) }
            try await wait("a széles módra", 10) { Displays.isActive(wide, on: self.physical) }
            arrange(ids)
            try await wait("a monitorok elrendezésére", 6) { self.arranged(ids) }
            try await wait("a képernyőlista frissülésére", 5) { self.screen(self.physical)?.frame.width == CGFloat(wide.width) }
            showOverlay()
            try await capture(ids)
        } catch {
            stop()
            throw error
        }
        startPointerGuard()
        running = true
    }

    func stop() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        streams.forEach { $0.stopCapture { _ in } }
        streams = []
        sinks = []
        overlay?.orderOut(nil)
        overlay = nil
        layers = []
        panels = []
        running = false
    }

    // MARK: Virtuális monitorok

    private func makePanel(_ name: String, _ serial: UInt32) throws -> CGVirtualDisplay {
        let d = CGVirtualDisplayDescriptor()
        d.setDispatchQueue(DispatchQueue.main)
        d.name = name
        d.maxPixelsWide = UInt32(width)
        d.maxPixelsHigh = UInt32(height)
        d.sizeInMillimeters = CGSize(width: 518, height: 518 * height / max(width, 1))
        d.vendorID = Displays.virtualVendor
        d.productID = 0x40A0 + serial
        d.serialNum = serial
        guard let panel = CGVirtualDisplay(descriptor: d) else { throw AppError("A macOS nem engedte a virtuális monitor létrehozását.") }
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 0
        s.modes = [CGVirtualDisplayMode(width: UInt32(width), height: UInt32(height), refreshRate: 60)]
        guard panel.apply(s) else { throw AppError("A virtuális monitor felbontása nem állítható be.") }
        return panel
    }

    private func configure(_ change: (CGDisplayConfigRef?) -> Void) {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        change(config)
        CGCompleteDisplayConfiguration(config, .forSession)
    }

    /// Rövid tükrözéssel a macOS minden ablakot átköltöztet a virtuális monitorokra.
    private func moveWindows(to target: CGDirectDisplayID) async throws {
        configure { _ = CGConfigureDisplayMirrorOfDisplay($0, self.physical, target) }
        try await wait("az ablakok áthelyezésére", 8) { CGDisplayMirrorsDisplay(self.physical) == target }
        try await Task.sleep(nanoseconds: 500_000_000)
        configure { _ = CGConfigureDisplayMirrorOfDisplay($0, self.physical, kCGNullDirectDisplay) }
        try await wait("a tükrözés végére", 8) { CGDisplayMirrorsDisplay(self.physical) == kCGNullDirectDisplay }
    }

    private func arrange(_ ids: [CGDirectDisplayID]) {
        configure { config in
            CGConfigureDisplayOrigin(config, ids[0], 0, 0)
            CGConfigureDisplayOrigin(config, ids[1], Int32(self.width), 0)
            CGConfigureDisplayOrigin(config, self.physical, Int32(self.width * 2), 0)
            if let own = Displays.builtin { CGConfigureDisplayOrigin(config, own, -Int32(CGDisplayBounds(own).width), 0) }
        }
    }

    private func arranged(_ ids: [CGDirectDisplayID]) -> Bool {
        let l = CGDisplayBounds(ids[0]), r = CGDisplayBounds(ids[1]), p = CGDisplayBounds(physical)
        return l.origin == .zero && r.minX == CGFloat(width) && p.minX >= r.maxX
    }

    private func wait(_ what: String, _ seconds: Double, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { throw AppError("Túl sokáig kellett várni \(what).") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: Kirajzolás

    private func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    private func showOverlay() {
        guard let frame = screen(physical)?.frame else { return }
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        w.backgroundColor = .black
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.setFrame(frame, display: false)
        let root = CALayer()
        root.backgroundColor = CGColor(gray: 0, alpha: 1)
        w.contentView?.layer = root
        w.contentView?.wantsLayer = true
        layers = (0..<2).map { _ in
            let layer = CALayer()
            layer.contentsGravity = .resize
            root.addSublayer(layer)
            return layer
        }
        overlay = w
        layoutLayers()
        w.orderFrontRegardless()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    private func screensChanged() {
        guard Displays.online().contains(physical), let frame = screen(physical)?.frame,
              Int(frame.width) == width * 2 else {
            stop()
            onLost?()
            return
        }
        overlay?.setFrame(frame, display: true)
        layoutLayers()
    }

    private func layoutLayers() {
        guard layers.count == 2, let b = overlay?.contentView?.bounds else { return }
        let left = CGRect(x: 0, y: 0, width: b.width / 2, height: b.height)
        let right = left.offsetBy(dx: b.width / 2, dy: 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers[0].frame = swapped ? right : left
        layers[1].frame = swapped ? left : right
        CATransaction.commit()
    }

    private func capture(_ ids: [CGDirectDisplayID]) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        for (i, id) in ids.enumerated() {
            guard let source = content.displays.first(where: { $0.displayID == id }) else {
                throw AppError("A(z) \(i + 1). virtuális monitor képe nem érhető el.")
            }
            let c = SCStreamConfiguration()
            c.width = width
            c.height = height
            c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            c.pixelFormat = kCVPixelFormatType_32BGRA
            c.showsCursor = true
            c.queueDepth = 4
            let stream = SCStream(filter: SCContentFilter(display: source, excludingWindows: []), configuration: c, delegate: nil)
            let sink = FrameSink(layers[i])
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "dokktwin.panel\(i)"))
            try await stream.startCapture()
            streams.append(stream)
            sinks.append(sink)
        }
    }

    // MARK: Egérmutató

    /// A mutató ne tévedjen a takart, valódi kijelzőre.
    private func startPointerGuard() {
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepPointer() }
        }
        RunLoop.main.add(t, forMode: .common)
        pointerTimer = t
    }

    private func keepPointer() {
        let ids = panels.map(\.displayID)
        guard ids.count == 2, arranged(ids), let at = CGEvent(source: nil)?.location,
              CGDisplayBounds(physical).contains(at) else { return }
        let r = CGDisplayBounds(ids[1])
        CGWarpMouseCursorPosition(CGPoint(x: r.maxX - 1, y: min(max(at.y, r.minY), r.maxY - 1)))
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

private final class FrameSink: NSObject, SCStreamOutput, @unchecked Sendable {
    private let layer: CALayer
    init(_ layer: CALayer) { self.layer = layer }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let image = CMSampleBufferGetImageBuffer(buffer),
              let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = surface
        CATransaction.commit()
        CATransaction.flush()
    }
}
