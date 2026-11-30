// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Inktray",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Inktray", targets: ["Inktray"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "InktrayCore"),
        .executableTarget(name: "Inktray", dependencies: ["InktrayCore", "CSQLite"]),
        .executableTarget(name: "InktrayCoreChecks", dependencies: ["InktrayCore"], path: "Tests/CoreChecks")
    ],
    swiftLanguageModes: [.v5]
)
