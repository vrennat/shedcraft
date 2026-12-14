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
      exclude: ["vendor/stretch/LICENSE.txt", "vendor/signalsmith-linear/LICENSE.txt"],
      sources: [
        "Render.mm", "Graph.cpp", "Stretch.cpp", "Tuning.cpp", "Chroma.cpp", "Bungee.cpp",
        "vendor/bungee/src", "vendor/bungee/pffft/pffft.c",
      ],
      cxxSettings: [
        .headerSearchPath("vendor"), .headerSearchPath("vendor/bungee"),
        .headerSearchPath("vendor/bungee/eigen"), .headerSearchPath("vendor/bungee/pffft"),
        .define("EIGEN_MPL2_ONLY"), .define("BUNGEE_VERSION", to: "\"f52feaf\""),
      ],
      linkerSettings: [
        .linkedFramework("AVFoundation"), .linkedFramework("AudioToolbox"),
        .linkedFramework("Accelerate"),
      ]),
    .target(name: "ShedAudio", dependencies: ["ShedCore", "ShedDSP"]),
    .target(name: "ShedAnalysis", dependencies: ["ShedCore", "ShedAudio", "ShedDSP"]),
    .executableTarget(name: "Bakeoff", dependencies: ["ShedAudio", "ShedDSP"]),
    .executableTarget(name: "ShedApp", dependencies: ["ShedCore", "ShedAudio", "ShedAnalysis"]),
    .testTarget(
      name: "ShedTests",
      dependencies: ["ShedApp", "ShedAudio", "ShedCore", "ShedDSP", "ShedAnalysis"]),
  ],
  cxxLanguageStandard: .cxx20
)
