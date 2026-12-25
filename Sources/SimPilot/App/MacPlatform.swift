import AppKit
import UniformTypeIdentifiers

extension Platform {
    static let mac = Platform(
        copyImage: { png in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
        },
        saveImage: { png in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            let stamp = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current)
                .year().month().day().dateTimeSeparator(.space)
                .time(includingFractionalSeconds: false).timeSeparator(.omitted))
            panel.nameFieldStringValue = "Simulator \(stamp).png"
            NSApp.activate()
            guard await panel.begin() == .OK, let url = panel.url else { return false }
            try png.write(to: url, options: .atomic)
            return true
        },
        openFolder: { NSWorkspace.shared.open($0) },
        showSimulatorApp: {
            guard let url = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: "com.apple.iphonesimulator")
            else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        })
}
