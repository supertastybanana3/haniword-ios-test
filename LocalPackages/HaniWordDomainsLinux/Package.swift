// swift-tools-version: 6.1
// HaniWord: 分野辞書の読み込み (AzooKeyCore/Sources/HaniWordDomains) を、iPad 版と同じ変換器の写し (../AzooKeyKanaKanjiConverter) で Linux で組んで試す。
// ソースと試験は iPad 版と同じファイル (リンク)。分野辞書の置き場は環境変数 HANIWORD_DOMAIN_DICTIONARIES で渡す
// 使い方: HANIWORD_DOMAIN_DICTIONARIES=$PWD/AzooKeyCore/Sources/HaniWordDomains/Dictionaries swift test --package-path LocalPackages/HaniWordDomainsLinux
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .define("HANIWORD_DOMAINS_FROM_ENV"),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "HaniWordDomainsLinux",
    dependencies: [
        .package(path: "../AzooKeyKanaKanjiConverter"),
    ],
    targets: [
        .target(
            name: "HaniWordDomains",
            path: "Sources/HaniWordDomains",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordDomainsTests",
            dependencies: [
                "HaniWordDomains",
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Tests/HaniWordDomainsTests",
            swiftSettings: swiftSettings
        ),
    ]
)
