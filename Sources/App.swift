import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Layout { case twin, wide }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let twin = TwinController()
    private let hint = HintWindow()
    private var work: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "DokkTwin")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        twin.onLost = { [weak self] in
            self?.alert("A két asztal leállt", "Megváltozott a dokkoló vagy a monitorok kapcsolata. Válaszd újra a „Két külön asztal” pontot.")
        }
    }

    func applicationWillTerminate(_ notification: Notification) { twin.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let busy = work != nil
        func add(_ title: String, _ action: Selector, enabled: Bool = true, on: Bool = false) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled
            i.state = on ? .on : .off
            menu.addItem(i)
        }
        add("Két külön asztal", #selector(startTwin), enabled: !busy, on: twin.running)
        add("Egy széles asztal", #selector(startWide), enabled: !busy)
        add("Tükrözés (gyári állapot)", #selector(startMirror), enabled: !busy)
        menu.addItem(.separator())
        add("Bal és jobb oldal cseréje", #selector(swap), enabled: twin.running, on: twin.swapped)
        add("Dokkoló ellenőrzése…", #selector(check), enabled: !busy)
        menu.addItem(.separator())
        add("Kilépés", #selector(quit))
    }

    @objc private func startTwin() {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            alert("Képernyőfelvételi engedély kell",
                  "A program a két virtuális asztal képét rajzolja ki a monitorokra. Engedélyezd a DokkTwint itt: Rendszerbeállítások → Adatvédelem és biztonság → Képernyő- és rendszerhang-felvétel, majd indítsd újra a programot.")
            return
        }
        run { try await self.activate(.twin) }
    }

    @objc private func startWide() { run { try await self.activate(.wide) } }

    @objc private func startMirror() {
        run {
            self.twin.stop()
            try await Task.detached { try HubLink.setSplit(false) }.value
            self.alert("Gyári mód beállítva", "Húzd ki, majd dugd vissza az egyik monitor kábelét a dokkolónál. Ha a dokkolót áramtalanítod, az is visszaállítja a gyári állapotot.")
        }
    }

    @objc private func swap() { twin.swapped.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func check() {
        run {
            let status = try await Task.detached { try HubLink.status() }.value
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(status.report, forType: .string)
            self.alert("A dokkoló állapota", status.report + "\n\n(A szöveg a vágólapra került.)")
        }
    }

    private func activate(_ layout: Layout) async throws {
        twin.stop()
        if Displays.wideTarget() == nil {
            let status = try await Task.detached { try HubLink.status() }.value
            guard status.recognized else {
                throw AppError("Ennek a dokkolónak a chipjét vagy firmware-ét a program nem ismeri fel, ezért nem nyúlt hozzá.\n\n" + status.report)
            }
            guard status.monitors == 2 else {
                throw AppError("Pontosan két bekapcsolt monitor kell a dokkolón, most \(status.monitors) látszik.")
            }
            try await Task.detached { try HubLink.setSplit(true) }.value
            try await waitForWide(status)
        }
        guard let target = Displays.wideTarget() else { throw AppError("A széles mód eltűnt. Próbáld újra.") }
        switch layout {
        case .wide: try Displays.apply(target.mode, to: target.display)
        case .twin: try await twin.start(on: target.display, wide: target.mode)
        }
    }

    /// A chip csak akkor kínálja a széles képet, ha újra észlel egy monitort.
    private func waitForWide(_ status: HubStatus) async throws {
        hint.show("Húzd ki az EGYIK monitor kábelét a dokkolóból, várj 3 másodpercet, majd dugd vissza.\n\nA laptop kábelét ne húzd ki.")
        defer { hint.close() }
        let end = Date().addingTimeInterval(120)
        while Displays.wideTarget() == nil {
            if hint.cancelled || Date() > end {
                let cancelled = hint.cancelled
                try? await Task.detached { try HubLink.setSplit(false) }.value
                if cancelled { throw CancellationError() }
                throw AppError("A dokkoló nem kínált széles képet. Ha a monitort valóban újradugtad, akkor a dokkoló firmware-éből valószínűleg hiányzik a képosztás.\n\n" + status.report)
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        work = Task { @MainActor in
            defer { self.work = nil }
            do { try await body() } catch is CancellationError {} catch {
                self.alert("Nem sikerült", error.localizedDescription)
            }
        }
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

/// Teendőt mutató ablak a MacBook saját kijelzőjén, amíg a külső monitorok villognak.
@MainActor
final class HintWindow: NSObject {
    private(set) var cancelled = false
    private var window: NSWindow?

    func show(_ text: String) {
        cancelled = false
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 15)
        label.preferredMaxLayoutWidth = 380
        let button = NSButton(title: "Mégse", target: self, action: #selector(cancel))
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 20, right: 24)
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "DokkTwin"
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.contentView = stack
        w.setContentSize(stack.fittingSize)
        let own = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == Displays.builtin
        }
        if let f = (own ?? NSScreen.main)?.visibleFrame {
            w.setFrameOrigin(NSPoint(x: f.midX - w.frame.width / 2, y: f.midY - w.frame.height / 2))
        }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }

    @objc private func cancel() { cancelled = true }
}
