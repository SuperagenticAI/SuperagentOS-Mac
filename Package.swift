// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
  name: "SuperagentOSMac",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "SuperagentOS", targets: ["SuperagentOS"]),
    .executable(name: "saos-mac", targets: ["saos-mac"]),
  ],
  dependencies: [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6", traits: [])
  ],
  targets: [
    .target(name: "ControlWire", path: "Sources/ControlWire"),
    .executableTarget(name: "saos-mac", dependencies: ["ControlWire"], path: "CLI"),
    .executableTarget(
      name: "SuperagentOS",
      dependencies: ["ControlWire", .product(name: "SwiftTerm", package: "SwiftTerm")],
      path: ".",
      exclude: [
        "scripts", "docs", "LICENSE", "dist", "Tests", "AppTests", "Assets", "README.md",
        "Sources/ControlWire", "CLI",
        "CHANGELOG.md", "CONTRIBUTING.md", "SECURITY.md",
        "Sources/Evidence.swift", "Sources/Probe.swift", "Sources/Launcher.swift",
      ],
      sources: ["App", "Sources"],
      resources: [.copy("Guest/control_guest.py")],
      linkerSettings: [.linkedLibrary("z")]),
    .testTarget(
      name: "AppTests", dependencies: ["SuperagentOS", "ControlWire", "saos-mac"], path: "AppTests"),
  ],
  swiftLanguageModes: [.v5]
)
