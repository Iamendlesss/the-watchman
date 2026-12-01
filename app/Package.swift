// swift-tools-version:6.0
// The Watchman's Mac app: a menu bar app that starts, stops and shows the paper bot.
// Build it with app/build.sh (Apple's command line tools are enough; Xcode is not needed).
import PackageDescription

let package = Package(
  name: "Watchman",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "Watchman", targets: ["Watchman"])],
  targets: [
    // Everything that can be tested without a screen: the status file, the ledger (read-only) and bot control.
    .target(name: "WatchmanCore", linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "Watchman", dependencies: ["WatchmanCore"]),
    // Draws the app icon at build time.
    .executableTarget(name: "MakeIcon"),
    .testTarget(name: "WatchmanCoreTests", dependencies: ["WatchmanCore"], resources: [.copy("Fixtures")]),
  ]
)
