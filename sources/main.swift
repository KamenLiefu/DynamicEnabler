import AppKit
import Foundation

let arguments = CommandLine.arguments

if arguments.contains("--help") || arguments.contains("-h") {
    CLI.printHelp()
    exit(0)
}

if arguments.contains("--geometry") {
    CLI.printGeometry()
    exit(0)
}

if let snapshotIndex = arguments.firstIndex(of: "--snapshot-all") {
    var directory: String? = nil
    if snapshotIndex + 1 < arguments.count, !arguments[snapshotIndex + 1].hasPrefix("--") {
        directory = arguments[snapshotIndex + 1]
    }
    _ = NSApplication.shared
    let url = URL(fileURLWithPath: directory ?? (FileManager.default.currentDirectoryPath + "/previews"))
    MainActor.assumeIsolated { SnapshotRenderer.renderAll(to: url) }
    exit(0)
}

let cliFlags: Set<String> = [
    "--enable", "--disable", "--autostart", "--no-autostart", "--layout", "--displays",
    "--demo", "--timer", "--brightness", "--summon", "--collapse", "--stop-timer", "--stop-demos",
    "--quit", "--status", "--open-notification-settings", "--open-accessibility-settings", "--inspect-notifications", "--watch-notifications", "--dump-notification-ax"
]
if !arguments.contains("--agent") && arguments.contains(where: { cliFlags.contains($0) }) {
    let code = CLI.run(Array(arguments.dropFirst()))
    exit(code)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
