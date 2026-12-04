import KeyboardExtensionUtils

// HaniWord: 空白キーの長押しのトラックパッドで、入力欄の文脈を読み、UTF-16 の数でカーソルを動かす
extension InputManager {
    /// カーソルの前後の見えている字 (入力中の字が無いときに使う)
    @MainActor func trackpadContext() -> (before: String, after: String) {
        (
            self.displayedTextManager.documentContextBeforeInput() ?? "",
            self.displayedTextManager.documentContextAfterInput ?? ""
        )
    }

    @MainActor func moveCursorForTrackpad(utf16Offset: Int) {
        self.displayedTextManager.moveCursor(utf16Offset: utf16Offset)
    }
}
