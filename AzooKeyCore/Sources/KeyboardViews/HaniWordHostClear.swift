//
//  HaniWordHostClear.swift
//  HaniWord: アプリの側が入力欄を空にした (チャットのアプリの送信ボタン) かの見分け。
//  iPadOS 27 では左の文脈に下線の字 (marked text) が入らないので、下線の字だけがある空の欄では、送信の前も後も左・中・右が空に見える。
//  そこで、自分で下線の字を書いた直後に控えた hasText が真だったのに今は偽で、左・中・右も空のときだけ「アプリが欄を空にした」とみる。
//  下線の字だけで hasText が初めから偽になる作りの欄では、替わりが起きないので何もしない (直らないが、ふつうに打つたびに入力を捨てる害も無い)
//

public enum HaniWordHostClear {
    /// アプリが欄を空にしたとみるか。hasTextAfterOwnWrite は自分で下線の字を書いた直後に控えた hasText、hasTextNow は今の hasText (読めなければ nil)
    public static func isHostCleared(hasOwnMarkedText: Bool, hasTextAfterOwnWrite: Bool?, hasTextNow: Bool?,
                                     left: String, center: String, right: String) -> Bool {
        guard hasOwnMarkedText, hasTextAfterOwnWrite == true, hasTextNow == false else {
            return false
        }
        return left.isEmpty && center.isEmpty && right.isEmpty
    }
}
