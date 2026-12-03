// swift-tools-version: 6.1
// HaniWord: 英字の打ち分けの入口 (AzooKeyCore/Sources/HaniWordEnglish) と、iPad 版と同じ版の変換器 (AzooKeyKanaKanjiConverter 5a9c4f6、Zenzai なし) を
// Linux で組んで試す (macOS の組み立てが使えないときの確かめ)。ソースは iPad 版と同じファイル (リンク)。表は環境変数 HANIWORD_TABLES で渡す
// 使い方: (cd HaniWordEnglish && cargo build --release --lib) のあと、
//   HANIWORD_TABLES=$PWD/../AzooKeyCore/Sources/HaniWordEnglish/Tables swift test --package-path linux -Xlinker -L$PWD/target/release
import PackageDescription

let package = Package(
    name: "HaniWordEnglishLinux",
    dependencies: [
        .package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter", revision: "5a9c4f672f627c8db48241a3abc22409257f92cb"),
    ],
    targets: [
        .systemLibrary(name: "HaniWordEnglishFFI", path: "Sources/HaniWordEnglishFFI"),
        .target(
            name: "HaniWordEnglish",
            dependencies: [
                "HaniWordEnglishFFI",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Sources/HaniWordEnglish",
            swiftSettings: [.define("HANIWORD_TABLES_FROM_ENV"), .enableUpcomingFeature("ExistentialAny")]
        ),
        .testTarget(
            name: "HaniWordEnglishTests",
            dependencies: [
                "HaniWordEnglish",
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            path: "Tests/HaniWordEnglishTests",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
    ]
)
