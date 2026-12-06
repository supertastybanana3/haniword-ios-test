// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .interoperabilityMode(.Cxx),
]

let package = Package(
    name: "AzooKeyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "SwiftUIUtils",
            targets: ["SwiftUIUtils"]
        ),
        .library(
            name: "KeyboardThemes",
            targets: ["KeyboardThemes"]
        ),
        .library(
            name: "KeyboardViews",
            targets: ["KeyboardViews"]
        ),
        .library(
            name: "AzooKeyUtils",
            targets: ["AzooKeyUtils"]
        ),
        .library(
            name: "KeyboardExtensionUtils",
            // HaniWord: 英字の打ち分け (HaniWordEnglish)・学習の守り (HaniWordLearning)・分野辞書 (HaniWordDomains) もキーボードの拡張にだけ入れる
            targets: ["KeyboardExtensionUtils", "HaniWordEnglish", "HaniWordLearning", "HaniWordDomains", "HaniWordAltInputCore", "HaniWordAltInput"]
        ),
        .library(
            name: "CustardKit",
            targets: ["CustardKit"]
        ),
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        // MARK: You must specify version which results reproductive and stable result
        // MARK: `_: .upToNextMinor(Version)` or `exact: Version` or `revision: Version`.
        // MARK: For develop branch, you can use `revision:` specification.
        // MARK: For main branch, you must use `upToNextMinor` specification.
        // HaniWord: 変換器は、本家 AzooKeyKanaKanjiConverter の 5a9c4f6 に HaniWord の Windows 版の変換器の直しを写し替えた写し
        // (../LocalPackages/AzooKeyKanaKanjiConverter、出どころは HANIWORD_PORT.txt)
        .package(path: "../LocalPackages/AzooKeyKanaKanjiConverter", traits: ["ZenzaiCPU"]),
    ],
    targets: [
        .target(
            name: "CustardKit",
            dependencies: [],
            exclude: ["README.md"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "SwiftUIUtils",
            dependencies: [
                .product(name: "SwiftUtils", package: "AzooKeyKanaKanjiConverter")
            ],
            resources: [],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "KeyboardThemes",
            dependencies: [
                "SwiftUIUtils",
                .product(name: "SwiftUtils", package: "AzooKeyKanaKanjiConverter"),
            ],
            resources: [],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "KeyboardViews",
            dependencies: [
                "SwiftUIUtils",
                "KeyboardThemes",
                "KeyboardExtensionUtils",
                "CustardKit",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            resources: [],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "AzooKeyUtils",
            dependencies: [
                "CustardKit",
                "KeyboardThemes",
                "KeyboardViews",
            ],
            resources: [],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "KeyboardExtensionUtils",
            dependencies: [
                "CustardKit",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            resources: [],
            swiftSettings: swiftSettings
        ),
        // HaniWord: 英字の打ち分け。判定は Windows 版の Rust (../HaniWordEnglish) を静的ライブラリにしたもの。
        // xcframework は組み立ての前に ../HaniWordEnglish/scripts/build_xcframework.sh で作る (リポジトリには入れない)
        .binaryTarget(
            name: "HaniWordEnglishFFI",
            path: "Binaries/HaniWordEnglishFFI.xcframework"
        ),
        .target(
            name: "HaniWordEnglish",
            dependencies: [
                "HaniWordEnglishFFI",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            resources: [.copy("Tables")],
            swiftSettings: swiftSettings,
            // Rust の標準ライブラリが乱数に使うことがある
            linkerSettings: [.linkedFramework("Security")]
        ),
        .testTarget(
            name: "HaniWordEnglishTests",
            dependencies: [
                "HaniWordEnglish",
                // 未確定の字の試験: キーボードの拡張のライブ変換 (Keyboard/Display/LiveConversionManager.swift へのリンク) と表示 (DisplayedTextManager) をそのまま通す
                "AzooKeyUtils",
                "KeyboardExtensionUtils",
                // 左の文脈のあとの続きの書き出し (HaniWordLeftPosDumpTests。作業の枝だけ): キーボードと同じ分野辞書を引く
                "HaniWordDomains",
                // 学習ありの書き出し (HaniWordLearnCtxDumpTests。作業の枝だけ): キーボードと同じ学習の守り
                "HaniWordLearning",
                .product(name: "SwiftUtils", package: "AzooKeyKanaKanjiConverter"),
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        // HaniWord: 日本語の配列の 1 段目の左のキーで切り替える入力の道の口 (HaniWordAltInputCore) と、その中身 (HaniWordAltInput)。
        // この repo の HaniWordAltInput は中身の無い既定の物 (作る物が無く、キーを押しても何もしない)。組み立てで中身を差し入れることがある
        .target(
            name: "HaniWordAltInputCore",
            dependencies: [
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "HaniWordAltInput",
            dependencies: [
                "HaniWordAltInputCore",
                "HaniWordEnglish",
                .product(name: "SwiftUtils", package: "AzooKeyKanaKanjiConverter"),
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordAltInputTests",
            dependencies: [
                "HaniWordAltInput",
                "HaniWordAltInputCore",
                "HaniWordEnglish",
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        // HaniWord: 学習の守り。Windows 版の変換サーバーの learn_guard.swift・learning_admission.swift を写したもの (FromWindows/、出どころは UPSTREAM.txt)。
        // 変換サーバーに結びつく関数は #if !HANIWORD_IPAD で外す (Windows 版と同じソースに戻せる)
        .target(
            name: "HaniWordLearning",
            dependencies: [
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            exclude: ["UPSTREAM.txt"],
            resources: [.copy("Tables")],
            swiftSettings: swiftSettings + [.define("HANIWORD_IPAD")]
        ),
        .testTarget(
            name: "HaniWordLearningTests",
            dependencies: [
                "HaniWordLearning",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings + [.define("HANIWORD_IPAD")]
        ),
        // HaniWord: 分野辞書 (専門語の辞書) と、いつも読む追加辞書・方言・くだけた言葉の辞書。Windows 版の辞書を azooKey の辞書の形に書き出したもの
        // (Dictionaries/、出どころは UPSTREAM.txt)。どれを引くかは本体アプリの設定 (AzooKeyUtils の HaniWordDomainsOffSetting・
        // HaniWordDialectsSetting・HaniWordInternetSlangSetting) で決め、キーボードが変換器に渡す。追加辞書はいつも引く
        .target(
            name: "HaniWordDomains",
            dependencies: [],
            exclude: ["UPSTREAM.txt", "main_reading_fixes.tsv", "kokugo_value_overrides.tsv", "core_ipad_words.tsv"],
            resources: [.copy("Dictionaries")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordDomainsTests",
            dependencies: [
                "HaniWordDomains",
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CustardKitTests",
            dependencies: [
                "CustardKit",
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "KeyboardExtensionUtilsTests",
            dependencies: [
                "KeyboardExtensionUtils",
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "AzooKeyUtilsTests",
            dependencies: [
                "AzooKeyUtils",
                "CustardKit",
                "KeyboardViews",
                // HaniWord: 絵文字の検索欄の試験 (NativePadEmojiTests) で、キーボードの表示 (DisplayedTextManager) と検索の表 (TextReplacer) を使う
                "KeyboardExtensionUtils",
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "KeyboardViewsTests",
            dependencies: [
                "KeyboardViews",
            ],
            swiftSettings: swiftSettings
        ),
    ]
)
