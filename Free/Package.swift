// swift-tools-version:6.2
// Для тестов логики и проверки на настоящей речи. Само приложение — ShprahFree.xcodeproj.
import PackageDescription

let package = Package(
    name: "ShprahFree",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "Logic", path: "Logic"),
        .executableTarget(name: "probe", dependencies: ["Logic"], path: "Probe"),
        .testTarget(name: "LogicTests", dependencies: ["Logic"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
