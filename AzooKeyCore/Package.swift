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
            // HaniWord: 英字の打ち分け (HaniWordEnglish)・外の機器からキーを受ける中継 (HaniWordRelay) もキーボードの拡張にだけ入れる
            targets: ["KeyboardExtensionUtils", "HaniWordEnglish", "HaniWordRelay"]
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
        .package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter", revision: "5a9c4f672f627c8db48241a3abc22409257f92cb", traits: ["ZenzaiCPU"]),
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
                .product(name: "SwiftUtils", package: "AzooKeyKanaKanjiConverter"),
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ],
            swiftSettings: swiftSettings
        ),
        // HaniWord: 外の機器 (PC など) で受けたキーを、ネットワークでキーボードの拡張に届ける中継の受け口
        .target(
            name: "HaniWordRelay",
            dependencies: [],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "HaniWordRelayTests",
            dependencies: [
                "HaniWordRelay",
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
