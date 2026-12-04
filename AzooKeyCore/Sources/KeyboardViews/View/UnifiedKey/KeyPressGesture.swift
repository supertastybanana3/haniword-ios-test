import SwiftUI

struct KeyPressValue {
    var time: Date
    var startLocation: CGPoint
    var location: CGPoint
    /// HaniWord: 今の触れた位置の、キーの中心からのずれ (pt)。分かるとき (iOS 27 の UIKit の道) だけ
    var fromKeyCenter: CGPoint?

    init(_ value: DragGesture.Value) {
        time = value.time
        startLocation = value.startLocation
        location = value.location
        fromKeyCenter = nil
    }

    init(time: Date, startLocation: CGPoint, location: CGPoint, fromKeyCenter: CGPoint? = nil) {
        self.time = time
        self.startLocation = startLocation
        self.location = location
        self.fromKeyCenter = fromKeyCenter
    }
}

@MainActor
struct KeyPressHandlers {
    var onChanged: (KeyPressValue) -> Void
    var onEnded: () -> Void
}

@MainActor
struct KeyPressGestureModifier: ViewModifier {
    var hitSize: CGSize
    var hitOffset: CGSize = .zero
    var flick: KeyPressHandlers
    var linear: KeyPressHandlers
    var onCancelled: () -> Void
    /// HaniWord: 離したときに指がほかの字のキーの上にあれば、そのキーを押したことにする (iPad の純正の「shift から字へ滑らせて大文字」)
    var slidesToKeyOnRelease = false
    /// HaniWord: ほかのキーから滑ってきた指で押されてよいか (字のキー)
    var acceptsSlideIn = false

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            content.overlay {
                ImmediateKeyGesture(
                    // 押せる面 (キーの間の空きの半分まで広げたもの) の中での、キーの中心の位置
                    keyCenter: CGPoint(x: hitSize.width / 2 - hitOffset.width, y: hitSize.height / 2 - hitOffset.height),
                    slidesToKeyOnRelease: slidesToKeyOnRelease,
                    acceptsSlideIn: acceptsSlideIn,
                    onChanged: { value in
                        flick.onChanged(value)
                        linear.onChanged(value)
                    },
                    onEnded: {
                        flick.onEnded()
                        linear.onEnded()
                    },
                    onCancelled: onCancelled
                )
                .frame(width: hitSize.width, height: hitSize.height)
                .offset(hitOffset)
            }
        } else {
            legacyGesture(content: content)
        }
        #else
        legacyGesture(content: content)
        #endif
    }

    private func legacyGesture(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: .zero, coordinateSpace: .global)
                .onChanged { flick.onChanged(KeyPressValue($0)) }
                .onEnded { _ in flick.onEnded() }
                .simultaneously(with:
                    DragGesture(minimumDistance: .zero)
                        .onChanged { linear.onChanged(KeyPressValue($0)) }
                        .onEnded { _ in linear.onEnded() }
                )
        )
    }
}

#if os(iOS)
import UIKit

// iOS 27 can defer zero-distance DragGesture updates near system gestures.
// Give each key a concrete UIKit hit-test surface, including its share of the
// spacing between keys. A recognizer bridged onto the SwiftUI hosting view can
// miss touches near the candidate bar before touchesBegan is ever called.
// Deliver the lifecycle directly from UIKit to preserve immediate touch-down.
@available(iOS 18.0, *)
struct ImmediateKeyGesture: UIViewRepresentable {
    var keyCenter: CGPoint = .zero
    var slidesToKeyOnRelease = false
    var acceptsSlideIn = false
    var onChanged: (KeyPressValue) -> Void
    var onEnded: () -> Void
    var onCancelled: () -> Void

    func makeUIView(context: Context) -> TouchSurface {
        let view = TouchSurface()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: TouchSurface, context: Context) {
        view.recognizer.keyCenter = keyCenter
        view.recognizer.slidesToKeyOnRelease = slidesToKeyOnRelease
        view.recognizer.acceptsSlideIn = acceptsSlideIn
        view.recognizer.onChanged = onChanged
        view.recognizer.onEnded = onEnded
        view.recognizer.onCancelled = onCancelled
    }

    static func dismantleUIView(_ view: TouchSurface, coordinator: ()) {
        view.recognizer.cancel()
        view.recognizer.isEnabled = false
    }

    final class TouchSurface: UIView {
        let recognizer = Recognizer()

        init() {
            super.init(frame: .zero)
            backgroundColor = .clear
            isOpaque = false
            isMultipleTouchEnabled = true
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            addGestureRecognizer(recognizer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    final class Recognizer: UIGestureRecognizer {
        var onChanged: ((KeyPressValue) -> Void)?
        var onEnded: (() -> Void)?
        var onCancelled: (() -> Void)?
        var keyCenter: CGPoint = .zero
        var slidesToKeyOnRelease = false
        var acceptsSlideIn = false
        private var trackedTouch: UITouch?
        private var startLocation: CGPoint = .zero

        private func fromKeyCenter(_ touch: UITouch) -> CGPoint? {
            guard let view else {
                return nil
            }
            let point = touch.location(in: view)
            return CGPoint(x: point.x - keyCenter.x, y: point.y - keyCenter.y)
        }

        // Observe the key's touch without preventing other recognizers.
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard trackedTouch == nil, let touch = touches.first else {
                return
            }
            trackedTouch = touch
            startLocation = touch.location(in: nil)
            onChanged?(KeyPressValue(time: Date(), startLocation: startLocation, location: startLocation, fromKeyCenter: fromKeyCenter(touch)))
            state = .began
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch) else {
                return
            }
            onChanged?(KeyPressValue(time: Date(), startLocation: startLocation, location: touch.location(in: nil), fromKeyCenter: fromKeyCenter(touch)))
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch) else {
                return
            }
            trackedTouch = nil
            // HaniWord: shift から字のキーへ滑らせて離したら、その字のキーを押したことにする (shift を離す前に入れるので大文字になる)
            if slidesToKeyOnRelease {
                self.tapKeyUnderReleasedTouch(touch)
            }
            onEnded?()
            state = .ended
        }

        private func tapKeyUnderReleasedTouch(_ touch: UITouch) {
            guard let view, let window = view.window else {
                return
            }
            guard !view.bounds.contains(touch.location(in: view)) else {
                return
            }
            let point = touch.location(in: window)
            var hit = window.hitTest(point, with: nil)
            while let current = hit, !(current is TouchSurface) {
                hit = current.superview
            }
            guard let surface = hit as? TouchSurface, surface !== view, surface.recognizer.acceptsSlideIn else {
                return
            }
            surface.recognizer.tapProgrammatically(at: point, in: window)
        }

        /// 滑ってきた指で押されたことにする (押して離す)
        fileprivate func tapProgrammatically(at windowPoint: CGPoint, in window: UIWindow) {
            guard trackedTouch == nil, let view else {
                return
            }
            let local = view.convert(windowPoint, from: window)
            let fromKeyCenter = CGPoint(x: local.x - keyCenter.x, y: local.y - keyCenter.y)
            onChanged?(KeyPressValue(time: Date(), startLocation: windowPoint, location: windowPoint, fromKeyCenter: fromKeyCenter))
            onEnded?()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch) else {
                return
            }
            cancel()
            state = .cancelled
        }

        override func reset() {
            cancel()
            super.reset()
        }

        fileprivate func cancel() {
            guard trackedTouch != nil else {
                return
            }
            trackedTouch = nil
            onCancelled?()
        }
    }
}

#endif
