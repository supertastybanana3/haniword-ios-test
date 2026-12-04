// swift-tools-version: 6.1
// HaniWord: キーボードの画面に結びつかない決まり (shift の状態の移り方・絵文字の検索) を Linux で組んで試す。
// ソースと試験は iPad 版と同じファイル (リンク)。
// 使い方: swift test --package-path LocalPackages/HaniWordKeyboardLogicLinux
import PackageDescription

let package = Package(
    name: "HaniWordKeyboardLogicLinux",
    targets: [
        .target(
            name: "HaniWordKeyboardLogic",
            path: "Sources/HaniWordKeyboardLogic"
        ),
        .testTarget(
            name: "HaniWordKeyboardLogicTests",
            dependencies: ["HaniWordKeyboardLogic"],
            path: "Tests/HaniWordKeyboardLogicTests"
        ),
    ]
)
