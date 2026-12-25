import Foundation

/// Puts `simpilot` on the PATH as a link to the copy inside the app.
enum CommandLineTool {
    static func install(_ tool: URL, at link: URL) throws {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: tool.path) else { throw CocoaError(.fileNoSuchFile) }
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Replaces an older link of ours; anything else that sits there is left alone.
        if let target = try? files.destinationOfSymbolicLink(atPath: link.path) {
            guard URL(fileURLWithPath: target).lastPathComponent == tool.lastPathComponent else {
                throw CocoaError(.fileWriteFileExists)
            }
            try files.removeItem(at: link)
        }
        try files.createSymbolicLink(at: link, withDestinationURL: tool)
    }
}
