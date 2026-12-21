// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "WorkingHoursHeadless",
  platforms: [.macOS(.v13)],
  products: [.executable(name: "whctl", targets: ["whctl"])],
  targets: [
    .target(name: "WorkingHoursKit", linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "whctl", dependencies: ["WorkingHoursKit"]),
    .testTarget(
      name: "WorkingHoursKitTests", dependencies: ["WorkingHoursKit"],
      resources: [.copy("schema.sql")]),
  ])
