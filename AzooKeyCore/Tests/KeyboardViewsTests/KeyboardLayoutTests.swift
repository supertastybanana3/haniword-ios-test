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

    func test_nativePadMetricsAreNotUsedForPhoneFloatingOrLandscape() {
        let contexts = [
            KeyboardLayoutContext(containerWidth: 390, orientation: .vertical, idiom: .phone),
            KeyboardLayoutContext(containerWidth: 320, orientation: .vertical, idiom: .pad),
            KeyboardLayoutContext(containerWidth: 1210, orientation: .horizontal, idiom: .pad),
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
