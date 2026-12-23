import AppKit

if CommandLine.arguments.contains("--status") {
    // Csak olvas: a dokkoló chipjének állapotát írja ki.
    do { print(try HubLink.status().report) } catch { print("Hiba: \(error.localizedDescription)") }
    for d in Displays.externals {
        let sizes = Set(Displays.modes(d).filter { !$0.scaled }.map { "\($0.width)x\($0.height)@\($0.refresh)" })
        print("Külső kijelző \(d): \(sizes.sorted().joined(separator: ", "))")
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
