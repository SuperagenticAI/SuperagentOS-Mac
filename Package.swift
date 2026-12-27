// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
  name: "SuperagentOSMac",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "SuperagentOS", targets: ["SuperagentOS"])],
  dependencies: [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6", traits: [])
  ],
  targets: [
    .executableTarget(
      name: "SuperagentOS",
      dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
      path: ".",
      exclude: [
        "scripts", "docs", "LICENSE", "dist", "Tests", "AppTests", "Assets", "README.md",
        "CHANGELOG.md", "CONTRIBUTING.md", "SECURITY.md",
        "Sources/Evidence.swift", "Sources/Probe.swift", "Sources/Launcher.swift",
      ],
      sources: ["App", "Sources"],
      linkerSettings: [.linkedLibrary("z")]),
    .testTarget(name: "AppTests", dependencies: ["SuperagentOS"], path: "AppTests"),
  ],
  swiftLanguageModes: [.v5]
)
