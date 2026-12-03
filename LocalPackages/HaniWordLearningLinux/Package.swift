// swift-tools-version: 6.1
// HaniWord: 学習の守り (AzooKeyCore/Sources/HaniWordLearning) を、iPad 版と同じ変換器の写し (../AzooKeyKanaKanjiConverter) で Linux で組んで試す。
// ソースと試験は iPad 版と同じファイル (リンク)。表は環境変数 HANIWORD_LEARNING_TABLES で渡す
// 使い方: HANIWORD_LEARNING_TABLES=$PWD/AzooKeyCore/Sources/HaniWordLearning/Tables swift test --package-path LocalPackages/HaniWordLearningLinux
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .define("HANIWORD_IPAD"),
    .define("HANIWORD_TABLES_FROM_ENV"),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "HaniWordLearningLinux",
    dependencies: [
        .package(path: "../AzooKeyKanaKanjiConverter"),
    ],
    targets: [
        .target(
            name: "HaniWordLearning",
            dependencies: [
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Sources/HaniWordLearning",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordLearningTests",
            dependencies: [
                "HaniWordLearning",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Tests/HaniWordLearningTests",
            swiftSettings: swiftSettings
        ),
    ]
)
