// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Practice",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "ShedAudio", targets: ["ShedAudio"]),
    .library(name: "ShedCore", targets: ["ShedCore"]),
  ],
  targets: [
    .target(name: "ShedCore"),
    .target(
      name: "ShedDSP",
      exclude: ["vendor/stretch/LICENSE.txt", "vendor/signalsmith-linear/LICENSE.txt"],
      cxxSettings: [.headerSearchPath("vendor")],
      linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("Accelerate")]),
    .target(name: "ShedAudio", dependencies: ["ShedCore", "ShedDSP"]),
    .executableTarget(name: "Bakeoff", dependencies: ["ShedAudio", "ShedDSP"]),
    .testTarget(name: "ShedTests", dependencies: ["ShedAudio", "ShedCore", "ShedDSP"]),
  ],
  cxxLanguageStandard: .cxx20
)
