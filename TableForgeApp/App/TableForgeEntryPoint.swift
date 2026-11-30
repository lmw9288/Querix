import SwiftUI

@main
enum TableForgeEntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServerRunner.runBlocking()
        } else {
            TableForgeApp.main()
        }
    }
}
