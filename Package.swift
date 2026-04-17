// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "xcode-context-mcp",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "xcode-context-mcp", targets: ["xcode-context-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "xcode-context-mcp",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk"),
            ],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/Info.plist",
                ]),
            ]
        ),
    ]
)
