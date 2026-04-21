// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "voicebox",
    platforms: [.macOS(.v14)],
    targets: [
        // Tiny Objective-C shim so Swift can catch `NSException` raised by
        // AppKit / AVFoundation APIs (e.g. AVAudioNode.installTap when the
        // underlying CoreAudio input is in a bad state).
        .target(
            name: "VoiceboxObjC",
            path: "Sources/VoiceboxObjC",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "voicebox",
            dependencies: ["VoiceboxObjC"],
            path: "Sources/voicebox"
        )
    ]
)
