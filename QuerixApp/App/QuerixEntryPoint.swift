import SwiftUI
import AppKit

@main
enum QuerixEntryPoint {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServerRunner.runBlocking()
        } else {
            if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let icon = NSImage(contentsOf: iconURL) {
                NSApplication.shared.applicationIconImage = icon
            }
            QuerixApp.main()
        }
    }
}
