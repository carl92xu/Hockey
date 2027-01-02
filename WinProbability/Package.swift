// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "NHLProbability", platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "NHLProbability", targets: ["NHLProbability"]),
    .executable(name: "Backtest", targets: ["Backtest"]),
  ],
  targets: [
    .target(name: "NHLProbability"),
    .executableTarget(name: "Backtest", dependencies: ["NHLProbability"]),
    .testTarget(name: "NHLProbabilityTests", dependencies: ["NHLProbability"]),
  ])
