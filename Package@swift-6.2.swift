// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "swift-extras-json",
    products: [
        .library(name: "ExtrasJSON", targets: ["ExtrasJSON"]),
    ],
    traits: [.trait(name: "OmitReflectionMetadata", description: "Omit reflection metadata from release builds")],
    targets: [
        .target(
            name: "ExtrasJSON",
            swiftSettings: [
                .unsafeFlags(
                    ["-Xfrontend", "-disable-reflection-metadata"],
                    .when(configuration: .release, traits: ["OmitReflectionMetadata"])
                ),
            ]
        ),
        .testTarget(name: "ExtrasJSONTests", dependencies: [
            .byName(name: "ExtrasJSON"),
        ]),
        .testTarget(name: "LearningTests", dependencies: [
            .byName(name: "ExtrasJSON"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
