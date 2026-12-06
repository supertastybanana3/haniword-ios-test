//
//  AltInput.swift
//  HaniWord: 日本語の配列の 1 段目の左のキーで切り替える入力の道の口。
//  中身 (HaniWordAltInput) が入っていない組み立てでは、作る物が無く (nil)、切り替えのキーを押しても何もしない
//

import Foundation
import KanaKanjiConverterModule

/// 入力の道が、キーボードの入力の管理に頼むこと
@MainActor public protocol AltInputHost: AnyObject {
    /// 入力中の字
    var altComposingText: ComposingText { get set }
    /// 入力欄の字を選んでいるか
    var altIsSelected: Bool { get }
    func altDeleteSelection()
    /// 変換器
    var altConverter: KanaKanjiConverter { get }
    /// 変換の頼みの設定 (打った字そのままの入力。zenzai は AI を使うか)
    func altRequestOptions(zenzai: Bool) -> ConvertRequestOptions
    func altZenzaiUsable() -> Bool
    /// 入力欄の左の字 (入力中の字を除く)
    var altLeftText: String { get }
    /// 入力中の字を見せる (liveText は入力中の字の代わりに見せる字)
    func altShow(liveText: String?)
    /// 入力中の字の頭を確定したあとに見せる
    func altShowCompleted(prefix: String)
    /// 入力中でないときに字をそのまま入れる
    func altInsert(_ text: String)
    /// 候補欄
    func altSetCandidates(_ candidates: [Candidate], selectFirst: Bool)
    /// 候補欄 (numbers は候補の位置 → 候補の前に出す番号。番号のキーで選べる候補)
    func altSetCandidates(_ candidates: [Candidate], selectFirst: Bool, numbers: [Int: AltCandidateNumber])
    /// 候補で確定する
    func altCommit(_ candidate: Candidate)
    /// 入力を止める
    func altEndComposition()
    /// ふつうの入力の確定 (切り替える前の入力中の字)
    func altEnter()
    var altLearningType: LearningType { get }
    /// 左の字を変換に渡すか (設定)
    var altUsesContext: Bool { get }
    /// OS のユーザ辞書・連絡先の語
    var altDynamicWords: [DicdataElement] { get }
    /// 変換の AI の重み
    var altWeightURL: URL { get }
    /// キーボードの中だけに置く物の置き場
    var altStoreDirectory: URL? { get }
    /// 設定で選んだ方言の名前 (分野辞書の「方言の語尾」)
    var altDialects: [String] { get }
    /// 候補を広く探すか (設定の試し)
    var altWideSearch: Bool { get }
    /// 大文字から英単語を読むか (設定の試し)
    var altEnglishWords: Bool { get }
    /// 設定でオフにした分野辞書の分野の名前
    var altDomainsOff: [String] { get }
}

/// 候補の前に出す番号
public struct AltCandidateNumber: Sendable, Equatable {
    public var number: Int
    /// 薄く出す (ほかの番号と働きの違う候補)
    public var dimmed: Bool

    public init(number: Int, dimmed: Bool = false) {
        self.number = number
        self.dimmed = dimmed
    }
}

public extension AltInputHost {
    func altSetCandidates(_ candidates: [Candidate], selectFirst: Bool, numbers _: [Int: AltCandidateNumber]) {
        self.altSetCandidates(candidates, selectFirst: selectFirst)
    }

    var altDialects: [String] {
        []
    }

    var altWideSearch: Bool {
        false
    }

    var altEnglishWords: Bool {
        false
    }

    var altDomainsOff: [String] {
        []
    }
}

/// 入力の道
@MainActor public protocol AltInputHandler: AnyObject {
    var isActive: Bool { get }
    /// 切り替える。使えないときは false
    func setActive(_ on: Bool) -> Bool
    /// 入力が終わった
    func reset()
    /// 打った並びに入れる字か
    func accepts(_ text: String) -> Bool
    func type(_ text: String)
    /// 打った並びに入れない字 (choice は候補欄で選んでいた表記)
    func punctuate(_ text: String, choice: String?)
    func deleteBackward(count: Int)
    func enter()
    /// 空白。候補ができていれば true (呼び出し側が次の候補を選ぶ)
    func space() -> Bool
    /// 候補を選んで確定する。この道で入力中でなければ false
    func select(_ candidate: Candidate) -> Bool
    /// 入力中の字の頭だけを覆う候補か
    func isHead(_ candidate: Candidate) -> Bool
    /// ふつうの入力で確定した候補
    func noteCommitted(_ candidate: Candidate)
    /// 学習を消したとき (この道がキーボードの中に覚えた物も消す)
    func forgetLearned()
    /// 変換を待たずに、今見えている字のまま確定する (キーボードを下げるときなど)
    func commitShown()
    /// 番号のキーで選ぶ候補 (候補欄でその番号を付けた候補)。選ばないときは nil (呼び出し側がその数字を字として入れる)
    func candidate(forNumber number: Int) -> Candidate?
}

public extension AltInputHandler {
    func candidate(forNumber _: Int) -> Candidate? {
        nil
    }
}

/// 入力の道のオン・オフの移り方
public enum AltInputToggle {
    public enum Event: Sendable, Equatable {
        /// 切り替えのキーを押した (available は使えるか)
        case key(available: Bool)
        /// キーボードの打つ言語が替わった
        case language(KeyboardLanguage)
    }

    /// 次の状態。英字を打つ面 (英語・ギリシャ語) に替わったら切る。日本語の面に戻っても切ったまま (キーでまた入れる)
    public static func next(_ on: Bool, _ event: Event) -> Bool {
        switch event {
        case let .key(available):
            return on ? false : available
        case let .language(language):
            switch language {
            case .en_US, .el_GR:
                return false
            case .ja_JP, .none:
                return on
            }
        }
    }
}
