// swift-tools-version: 6.1
// HaniWord: 学習の効きすぎの根の直し (HaniWordLearningLift) の前後を、比べの組で数える (手で起こす job だけで流す。組は暗号で渡す)。
// キーボードと同じ変換器の写し・分野辞書 (いつも読む追加辞書)・学習の守り (L2) を Linux で組む。ソースは iPad 版と同じファイル (リンク)
// 使い方: HANIWORD_DOMAIN_DICTIONARIES=… HANIWORD_LEARNING_TABLES=… HANIWORD_LEARN_PLAN=<組.jsonl> HANIWORD_LEARN_OUT=<置き場> \
//   swift test -c release --package-path LocalPackages/HaniWordLearningMeasureLinux
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .define("HANIWORD_IPAD"),
    .define("HANIWORD_TABLES_FROM_ENV"),
    .define("HANIWORD_DOMAINS_FROM_ENV"),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "HaniWordLearningMeasureLinux",
    dependencies: [
        .package(path: "../AzooKeyKanaKanjiConverter"),
    ],
    targets: [
        .target(
            name: "HaniWordDomains",
            path: "Sources/HaniWordDomains",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "HaniWordLearning",
            dependencies: [
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Sources/HaniWordLearning",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordLearningMeasureTests",
            dependencies: [
                "HaniWordDomains",
                "HaniWordLearning",
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Tests/HaniWordLearningMeasureTests",
            swiftSettings: swiftSettings
        ),
    ]
)
