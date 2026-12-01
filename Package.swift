// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NOTCH",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NotchCore", targets: ["NotchCore"]),
        .executable(name: "NotchApp", targets: ["NotchApp"]),
    ],
    dependencies: [
        // Terminal real (VT100/xterm) para la pestaña Terminal: emulador
        // maduro con LocalProcess (PTY) — sin esto tocaría reinventar
        // secuencias ANSI para lanzar opencode/claude.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.99.0"),
    ],
    targets: [
        .target(name: "NotchCore", path: "Sources/NotchCore", resources: [.process("Resources")]),
        .executableTarget(
            name: "NotchApp",
            dependencies: [
                "NotchCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Sources/NotchApp",
            resources: [.process("Resources")]
        ),
        .testTarget(name: "NotchCoreTests", dependencies: ["NotchCore"], path: "Tests/NotchCoreTests"),
    ]
)
