// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "IPhoneMirror",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "IPhoneMirror", path: "Sources/IPhoneMirror")]
)
