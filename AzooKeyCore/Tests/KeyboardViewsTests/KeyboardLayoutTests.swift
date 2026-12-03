import KeyboardViews
import XCTest

final class KeyboardLayoutTests: XCTestCase {
    func test_phoneVerticalHeightUsesContainerWidth() {
        let context = KeyboardLayoutContext(
            containerWidth: 390,
            orientation: .vertical,
            idiom: .phone
        )

        XCTAssertEqual(
            Design.keyboardHeight(context: context),
            51 / 74 * 390 + 12,
            accuracy: 0.001
        )
    }

    func test_padVerticalHeightUsesNativeMetrics() {
        // キーの寸法は iPadOS 27 の純正（11 インチ縦）に合わせ、OS が上下に描く帯の分を除いて 305pt、
        // keyboardScreenBottomPadding の 2 を足して 307 になる。
        for width in [768.0, 834.0, 1032.0] {
            let context = KeyboardLayoutContext(
                containerWidth: width,
                orientation: .vertical,
                idiom: .pad
            )

            XCTAssertTrue(Design.usesNativePadMetrics(context: context))
            XCTAssertEqual(
                Design.keyboardHeight(context: context) + Design.keyboardScreenBottomPadding,
                307,
                accuracy: 0.001
            )
        }
    }

    func test_padHorizontalHeightUsesNativeMetrics() {
        // 横のキーの寸法も iPadOS 27 の純正（11 インチ横）に合わせ、OS が上下に描く帯の分を除いて 389.5pt、
        // keyboardScreenBottomPadding の 2 を足して 391.5 になる。
        for width in [1024.0, 1180.0, 1210.0, 1376.0] {
            let context = KeyboardLayoutContext(
                containerWidth: width,
                orientation: .horizontal,
                idiom: .pad
            )

            XCTAssertTrue(Design.usesNativePadMetrics(context: context))
            XCTAssertEqual(
                Design.keyboardHeight(context: context) + Design.keyboardScreenBottomPadding,
                391.5,
                accuracy: 0.001
            )
        }
    }

    func test_nativePadMetricsMatchMeasuredLandscapeKeys() {
        // 横の純正（画面 1210pt）: 1 段目の上端から 4 段目の下端まで 4×73.75 + 3×12 = 331pt、下の余白は 6.5＋2 に OS の帯 22.5
        let metrics = Design.NativePadMetrics.landscape
        XCTAssertEqual(metrics.keyHeight * 4 + metrics.verticalGap * 3, 331, accuracy: 0.001)
        XCTAssertEqual(metrics.keysBottomMargin + Design.keyboardScreenBottomPadding + 22.5, 31, accuracy: 0.001)
        // 25 列の格子の 1 列の幅（ピッチ）は (1210 − 15×2 + 14.5) / 25 = 47.78pt、字のキーは 2 列で 81.06pt（純正 163px）
        let pitch = (1210 - metrics.sideMargin * 2 + metrics.horizontalGap) / 25
        XCTAssertEqual(pitch * 2 - metrics.horizontalGap, 81.06, accuracy: 0.01)
    }

    func test_nativePadMetricsAreNotUsedForPhoneOrFloating() {
        let contexts = [
            KeyboardLayoutContext(containerWidth: 390, orientation: .vertical, idiom: .phone),
            KeyboardLayoutContext(containerWidth: 844, orientation: .horizontal, idiom: .phone),
            KeyboardLayoutContext(containerWidth: 320, orientation: .vertical, idiom: .pad),
            KeyboardLayoutContext(containerWidth: 320, orientation: .horizontal, idiom: .pad),
        ]
        for context in contexts {
            XCTAssertFalse(Design.usesNativePadMetrics(context: context))
        }
    }

    func test_narrowPadUsesPhoneVerticalRatio() {
        let context = KeyboardLayoutContext(
            containerWidth: 320,
            orientation: .horizontal,
            idiom: .pad
        )

        XCTAssertEqual(
            Design.keyboardHeight(context: context),
            51 / 74 * 320 + 12,
            accuracy: 0.001
        )
    }

    func test_upsideComponentHeightUsesSameContext() {
        let context = KeyboardLayoutContext(
            containerWidth: 600,
            orientation: .horizontal,
            idiom: .pad
        )
        let baseHeight = Design.keyboardHeight(context: context)
        let expandedHeight = Design.keyboardHeight(
            context: context,
            upsideComponent: .supplementaryCandidates
        )

        XCTAssertEqual(
            Design.upsideComponentHeight(.supplementaryCandidates, context: context),
            expandedHeight - baseHeight,
            accuracy: 0.001
        )
    }
}
