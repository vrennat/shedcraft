// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Practice",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "ShedAudio", targets: ["ShedAudio"]),
    .library(name: "ShedCore", targets: ["ShedCore"]),
  ],
  targets: [
    .target(name: "ShedCore"),
    .target(
      name: "ShedDSP",
      linkerSettings: [
        .linkedFramework("AVFoundation"), .linkedFramework("AudioToolbox"),
        .linkedFramework("Accelerate"),
      ]),
    .target(name: "ShedAudio", dependencies: ["ShedCore", "ShedDSP"]),
    .target(name: "ShedAnalysis", dependencies: ["ShedCore", "ShedAudio", "ShedDSP"]),
    .executableTarget(name: "ShedApp", dependencies: ["ShedCore", "ShedAudio", "ShedAnalysis"]),
    .testTarget(
      name: "ShedTests",
      dependencies: ["ShedApp", "ShedAudio", "ShedCore", "ShedDSP", "ShedAnalysis"]),
  ],
  cxxLanguageStandard: .cxx20
)
