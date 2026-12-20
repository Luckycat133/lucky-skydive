// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Skydive",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Skydive", targets: ["Skydive"]),
        .executable(name: "SkydiveHelper", targets: ["SkydiveHelper"]),
        .library(name: "SkydiveSupport", targets: ["SkydiveSupport"]),
        .library(name: "SkyPermissions", targets: ["SkyPermissions"]),
        .library(name: "AccessibilitySupport", targets: ["AccessibilitySupport"]),
        .library(name: "DesktopCapture", targets: ["DesktopCapture"]),
        .library(name: "DesktopControl", targets: ["DesktopControl"]),
        .library(name: "SkydiveTransceiver", targets: ["SkydiveTransceiver"])
    ],
    targets: [
        .target(
            name: "SkydiveSupport",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "SkyPermissions",
            dependencies: ["SkydiveSupport"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("LocalAuthentication")
            ]
        ),
        .target(
            name: "AccessibilitySupport",
            dependencies: ["SkydiveSupport"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .target(
            name: "DesktopCapture",
            dependencies: ["SkydiveSupport"],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("Speech"),
                .linkedFramework("Vision")
            ]
        ),
        .target(
            name: "DesktopControl",
            dependencies: ["SkydiveSupport", "AccessibilitySupport"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .target(
            name: "SkydiveTransceiver",
            dependencies: [
                "SkydiveSupport",
                "DesktopControl",
                "DesktopCapture",
                "AccessibilitySupport"
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "Skydive",
            dependencies: [
                "SkydiveSupport",
                "SkyPermissions",
                "AccessibilitySupport",
                "DesktopCapture",
                "DesktopControl",
                "SkydiveTransceiver"
            ],
            resources: [
                .copy("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "SkydiveHelper",
            dependencies: ["SkydiveSupport"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "SkydiveCoreTests",
            dependencies: [
                "SkydiveSupport",
                "SkyPermissions",
                "AccessibilitySupport",
                "DesktopCapture",
                "DesktopControl",
                "SkydiveTransceiver"
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("AVFoundation")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
