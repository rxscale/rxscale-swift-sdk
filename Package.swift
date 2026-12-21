// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RxScalePatientKit",
    // The questionnaire, chat and storefront screens' texts are localized (English and German).
    defaultLocalization: "en",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "RxScaleCore", targets: ["RxScaleCore"]),
        .library(name: "RxScaleUI", targets: ["RxScaleUI"]),
        .library(name: "RxScaleScheduling", targets: ["RxScaleScheduling"]),
        .library(name: "RxScaleQuestionnaire", targets: ["RxScaleQuestionnaire"]),
        .library(name: "RxScaleChat", targets: ["RxScaleChat"]),
        .library(name: "RxScaleStorefront", targets: ["RxScaleStorefront"]),
    ],
    targets: [
        .target(name: "RxScaleCore"),
        .target(name: "RxScaleUI", dependencies: ["RxScaleCore"]),
        .target(
            name: "RxScaleScheduling",
            dependencies: ["RxScaleCore"],
            // The privacy manifest: the data the target sends to the RxScale API.
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "RxScaleQuestionnaire",
            dependencies: ["RxScaleCore", "RxScaleUI"],
            resources: [
                // The questionnaire page, copied as it is.
                .copy("Resources/renderer"),
                .process("Strings"),
                // The privacy manifest: the data the target sends to the RxScale API.
                .copy("PrivacyInfo.xcprivacy"),
            ]
        ),
        .target(
            name: "RxScaleChat",
            dependencies: ["RxScaleCore", "RxScaleUI"],
            // The chat screen's texts are localized (English and German). The privacy manifest: the
            // data the target sends to the RxScale API.
            resources: [.process("Strings"), .copy("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "RxScaleStorefront",
            // The questionnaire step shows the questionnaire screen with the storefront's model.
            dependencies: ["RxScaleCore", "RxScaleUI", "RxScaleQuestionnaire"],
            // The storefront flow's texts are localized (English and German). The privacy manifest:
            // the data the target sends to the RxScale API, and its use of UserDefaults.
            resources: [.process("Strings"), .copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "RxScaleCoreTests",
            dependencies: ["RxScaleCore"],
            resources: [.copy("Resources/conformance")]
        ),
        .testTarget(name: "RxScaleUITests", dependencies: ["RxScaleUI", "RxScaleCore"]),
        .testTarget(
            name: "RxScaleSchedulingTests",
            dependencies: ["RxScaleScheduling", "RxScaleCore"],
            resources: [.copy("Resources/conformance")]
        ),
        .testTarget(
            name: "RxScaleQuestionnaireTests",
            dependencies: ["RxScaleQuestionnaire", "RxScaleCore", "RxScaleUI"],
            resources: [.copy("Resources/conformance")]
        ),
        .testTarget(
            name: "RxScaleChatTests",
            dependencies: ["RxScaleChat", "RxScaleCore", "RxScaleUI"],
            resources: [.copy("Resources/conformance")]
        ),
        .testTarget(
            name: "RxScaleStorefrontTests",
            dependencies: ["RxScaleStorefront", "RxScaleCore", "RxScaleUI", "RxScaleQuestionnaire"],
            resources: [.copy("Resources/conformance")]
        ),
    ],
    // Swift 6 tools (Xcode 16 or later); the code is in the Swift 5 language mode.
    swiftLanguageModes: [.v5]
)
