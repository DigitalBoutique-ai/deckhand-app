// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Deckhand",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DeckhandCore", targets: ["DeckhandCore"]),
        .executable(name: "Deckhand", targets: ["Deckhand"]),
    ],
    targets: [
        .target(name: "DeckhandCore", path: "Sources/DeckhandCore"),
        .executableTarget(name: "Deckhand", dependencies: ["DeckhandCore"], path: "Sources/Deckhand"),
        // Self-check runner. Command Line Tools ship without a working XCTest/Swift Testing,
        // so checks run as a plain executable: `swift run DeckhandChecks`.
        .executableTarget(name: "DeckhandChecks", dependencies: ["DeckhandCore"], path: "Sources/DeckhandChecks"),
    ],
    swiftLanguageModes: [.v6]
)
