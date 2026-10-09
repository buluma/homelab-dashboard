// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeimdalDashboard",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "HeimdalDashboard", targets: ["HeimdalDashboard"])],
    targets: [
        .executableTarget(name: "HeimdalDashboard"),
        .testTarget(name: "HeimdalDashboardTests", dependencies: ["HeimdalDashboard"])
    ],
    swiftLanguageModes: [.v6]
)
