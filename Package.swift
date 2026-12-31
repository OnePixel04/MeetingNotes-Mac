// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MeetingNotes",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "MeetingNotes", targets: ["MeetingNotes"])],
    targets: [.executableTarget(name: "MeetingNotes", path: "Sources/MeetingNotes")],
    swiftLanguageModes: [.v5]
)
