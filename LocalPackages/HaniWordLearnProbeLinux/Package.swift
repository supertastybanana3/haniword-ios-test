// swift-tools-version: 6.1
// HaniWord: 学習の効き方を 1 項目ずつ見る道具 (辞書だけ、Linux)。キーボードと同じ変換器の写し・いつも読む追加辞書・学習の守りを組む。
// 使い方: HANIWORD_DICTIONARY=<本体の辞書の Dictionary> HANIWORD_DOMAIN_DICTIONARIES=… HANIWORD_LEARNING_TABLES=… \
//   swift run -c release --package-path LocalPackages/HaniWordLearnProbeLinux LearnProbe <組.jsonl> [設定の名前 ...]
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .define("HANIWORD_IPAD"),
    .define("HANIWORD_TABLES_FROM_ENV"),
    .define("HANIWORD_DOMAINS_FROM_ENV"),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "HaniWordLearnProbeLinux",
    dependencies: [
        .package(path: "../AzooKeyKanaKanjiConverter"),
    ],
    targets: [
        .target(name: "HaniWordDomains", path: "Sources/HaniWordDomains", swiftSettings: swiftSettings),
        .target(
            name: "HaniWordLearning",
            dependencies: [.product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter")],
            path: "Sources/HaniWordLearning",
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "LearnProbe",
            dependencies: [
                "HaniWordDomains",
                "HaniWordLearning",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Sources/LearnProbe",
            swiftSettings: swiftSettings
        ),
    ]
)
