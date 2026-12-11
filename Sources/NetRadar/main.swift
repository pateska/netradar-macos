import Foundation

// `NetRadar --mcp`: stdio MCP híd (Claude Desktop stb.), különben a normál app.
if CommandLine.arguments.contains("--mcp") {
    MCPBridge.run()
}
NetRadarApp.main()
