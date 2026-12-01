import SwiftUI
import AppKit

@main
struct PowerLevelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var monitor = SystemMonitor()

    var body: some Scene {
        MenuBarExtra {
            ScouterView(monitor: monitor)
        } label: {
            MenuBarLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Hides the Dock icon when launched with `swift run` (the .app bundle also sets LSUIElement).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--mascot-snapshot"), args.count > i + 1 {
            MascotSnapshot.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
    }
}

/// What you see in the menu bar: form icon, current power level and (optionally) network speed.
struct MenuBarLabel: View {
    @ObservedObject var monitor: SystemMonitor

    /// A menu bar label shows one image and one text, so everything after the icon is a single string.
    private var text: String {
        var parts: [String] = []
        if monitor.showNumber {
            parts.append(monitor.form == .ultraInstinct ? "9000+!" : monitor.powerLevel.formatted())
        }
        if monitor.showNetwork {
            parts.append("↓\(SystemMonitor.rate(monitor.downloadRate, compact: true)) ↑\(SystemMonitor.rate(monitor.uploadRate, compact: true))")
        }
        return parts.joined(separator: "  ")
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: monitor.form.symbol)
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
    }
}
