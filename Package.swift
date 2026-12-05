// swift-tools-version: 6.1
import PackageDescription
let package = Package(
    name: "Coda",
    platforms: [.macOS(.v15), .iOS(.v16)],
    products: [.executable(name: "Coda", targets: ["CodaLauncher"]),
               .library(name: "CodaCore", targets: ["CodaCore"])],
    targets: [
        .target(name: "CodaCore", path: "Sources/CodaLocal", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "CodaLauncher", dependencies: ["CodaCore"], path: "Sources/MacOS", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "CodaCoreTests", dependencies: ["CodaCore"], path: "Tests/CodaCoreTests", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
