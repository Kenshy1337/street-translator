// swift-tools-version:5.9
// Нужен только для быстрых тестов логики (`swift test`). Само приложение — StreetTranslator.xcodeproj.
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "Core", path: "StreetTranslator/Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
        // Стенд с настоящим Gemini. Без BENCH_DIR и ключа пропускается.
        .testTarget(name: "BenchTests", dependencies: ["Core"], path: "Tests/BenchTests"),
    ]
)
