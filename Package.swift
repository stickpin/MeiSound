// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MeiSound",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "MeiSound",
            path: "Sources/MeiSound",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOBluetooth")
            ]
        )
    ]
)
