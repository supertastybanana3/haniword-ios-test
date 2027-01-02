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

    /// アプリが欄を空にしたすぐあとに、自分の下線の字 (手が止まったあとの清書など) が遅れて届いて、空の欄にそれだけが残ったとみるか。
    /// 欄には字があるので hasText は真のままで、isHostCleared では見分けられない。替わる前にほかの字があり、今は左・中・右が空なのに hasText が真で、
    /// 自分で下線の字を書いた直後 (leftoverWindow まで) のときだけ真。前もあとも空の欄では、自分の書き込みの知らせと見分けられないので何もしない
    public static let leftoverWindow = 1_000
    public static func isLeftoverAfterHostClear(hasOwnMarkedText: Bool, hasTextNow: Bool?, millisecondsSinceOwnWrite: Int?, hadOtherText: Bool,
                                                left: String, center: String, right: String) -> Bool {
        guard hasOwnMarkedText, hasTextNow == true, hadOtherText, let elapsed = millisecondsSinceOwnWrite, elapsed <= self.leftoverWindow else {
            return false
        }
        return left.isEmpty && center.isEmpty && right.isEmpty
    }
}
