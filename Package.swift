// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HomelabDashboard",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "HomelabDashboard", targets: ["HomelabDashboard"])],
    targets: [
        .executableTarget(name: "HomelabDashboard"),
        .testTarget(name: "HomelabDashboardTests", dependencies: ["HomelabDashboard"])
    ],
    swiftLanguageModes: [.v6]
)
