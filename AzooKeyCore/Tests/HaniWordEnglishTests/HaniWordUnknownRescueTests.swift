//
//  HaniWordUnknownRescueTests.swift
//  HaniWord: 辞書に無い語の継ぎはぎを 1 語のかな・カタカナに戻す決まり (HaniWordUnknownRescue)。語は自作 (樫野・ゼル・フォ など)。
//  品詞の連接は試験用の決まった値 (未知語の品詞 1288 とのつながりは -1、ほかは -6) で、決まりの形だけを確かめる。
//  iPad のシミュレーターと Linux の両方で流す
//

@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

final class HaniWordUnknownRescueTests: XCTestCase {
    private func w(_ word: String, _ ruby: String, _ lcid: Int, _ rcid: Int? = nil, _ value: PValue, metadata: DicdataElementMetadata = .empty) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, lcid: lcid, rcid: rcid ?? lcid, mid: 501, value: value, metadata: metadata)
    }

    private let connection: (Int, Int) -> PValue = { a, b in a == 1288 || b == 1288 ? -1 : -6 }

    private func rescued(_ words: [DicdataElement], plain: HaniWordUnknownRescue.Plain = .katakana, left: Int? = nil,
                         prefixes: Set<String> = ["オ", "ゴ"]) -> String? {
        HaniWordUnknownRescue.rescue(words, leftRcid: left, plain: plain, connection: self.connection, isPrefixReading: { prefixes.contains($0) })?.text
    }

    func testPrefixAndProperNameBecomeOneWord() {
        let words = [self.w("お", "オ", 560, nil, -3.5), self.w("樫野", "カシノ", 1290, nil, -10)]
        // 文頭・助詞のあと (左の品詞) で 1 語 (E3s)。外来の手がかりが無いので表記は設定どおり
        XCTAssertEqual(self.rescued(words), "オカシノ")
        XCTAssertEqual(self.rescued(words, plain: .hiragana), "おかしの")
        XCTAssertEqual(self.rescued(words, left: 156), "オカシノ")
        let result = HaniWordUnknownRescue.rescue(words, leftRcid: nil, plain: .katakana, connection: self.connection, isPrefixReading: { _ in false })
        XCTAssertEqual(result?.data.count, 1)
        XCTAssertEqual(result?.data.first?.lcid, 1288)
        XCTAssertEqual(result?.data.first?.ruby, "オカシノ")
        XCTAssertEqual(result?.evidences.first?.evidence, "E3s")
        // 「の＋お」の句の語のあと: 終わりの接頭詞を切り出し、句の語の頭の助詞は残す
        let phrase = [self.w("のお", "ノオ", 368, 560, -6), self.w("樫野", "カシノ", 1290, nil, -10)]
        XCTAssertEqual(self.rescued(phrase), "のオカシノ")
        XCTAssertEqual(HaniWordUnknownRescue.rescue(phrase, leftRcid: nil, plain: .katakana, connection: self.connection, isPrefixReading: { $0 == "オ" })?.data.map(\.ruby),
                       ["ノ", "オカシノ"])
    }

    func testPrefixAndLowValueKanjiNumeralWordBecomeOneWord() {
        // お＋値の低い漢数字の語 (左の品詞が 数 でない) は 1 語 (E3n)。値の高い語・数 (1295) の語・数字を打った読みは替えない
        let low = [self.w("お", "オ", 560, nil, -3.5), self.w("八方", "ハッポウ", 1285, nil, -12)]
        XCTAssertEqual(HaniWordUnknownRescue.rescue(low, leftRcid: nil, plain: .katakana, connection: self.connection, isPrefixReading: { _ in false })?.evidences.first?.evidence, "E3n")
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("八方", "ハッポウ", 1285, nil, -8)]))
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("八方", "ハッポウ", 1295, nil, -12)]))
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("八方", "8ポウ", 1285, nil, -12)]))
    }

    func testNumberCounterAndOrdinaryNounAreKept() {
        // お＋数＋助数詞・お＋ふつうの名詞 は替えない
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("五", "ゴ", 1295, nil, -5.8), self.w("台", "ダイ", 1300, nil, -6.4)]))
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("菓子", "カシ", 1285, nil, -7), self.w("屋", "ヤ", 1300, nil, -6)]))
        // 数接続の接頭詞 (第) ＋ かなで打った数字の語 は替えない
        XCTAssertNil(self.rescued([self.w("第", "ダイ", 558, nil, -3), self.w("3個", "サンコ", 1288, nil, -9)]))
    }

    func testShortFragmentsBecomeOneWord() {
        // 値の低い短い語 3 つの細切れ (E4)。外来の手がかり (フォ) があればいつもカタカナ
        let low = [self.w("ゼル", "ゼル", 1288, nil, -12), self.w("フォ", "フォ", 1288, nil, -12), self.w("林", "リン", 1285, nil, -12)]
        XCTAssertEqual(self.rescued(low, plain: .hiragana), "ゼルフォリン")
        XCTAssertEqual(HaniWordUnknownRescue.rescue(low, leftRcid: nil, plain: .katakana, connection: self.connection, isPrefixReading: { _ in false })?.evidences.first?.evidence, "E4")
        // 辞書でよく引ける漢字の名前 (表記に漢字・読み 2 字以上・値 -11.0 より上の固有名詞) の並びは細切れに数えない
        let names = [self.w("萩", "ハギ", 1290, nil, -8.5), self.w("宇野", "ウノ", 1293, nil, -8.2), self.w("家", "ケ", 1285, nil, -12)]
        XCTAssertNil(self.rescued(names))
        // 同じ並びで名前の値が低い (-11.0 以下) なら細切れに数える
        let lowNames = [self.w("萩", "ハギ", 1290, nil, -12), self.w("宇野", "ウノ", 1293, nil, -12), self.w("家", "ケ", 1285, nil, -12)]
        XCTAssertEqual(self.rescued(lowNames), "ハギウノケ")
        // 同じ並びで値が高い (字あたり -4.0 以上) なら替えない
        let high = [self.w("ゼル", "ゼル", 1288, nil, -2), self.w("フォ", "フォ", 1288, nil, -2), self.w("林", "リン", 1285, nil, -2)]
        XCTAssertNil(self.rescued(high))
    }

    func testTrimsKanjiNounAtTheEdgeAndKeepsProtectedSpans() {
        // 区間の端の漢字の名詞 (値 -11.5 より上) は外れ、残りだけが 1 語に
        let words = [self.w("お", "オ", 560, nil, -3.5), self.w("樫野", "カシノ", 1290, nil, -10), self.w("駅", "エキ", 1285, nil, -6)]
        XCTAssertEqual(self.rescued(words), "オカシノ駅")
        // 登録した語・学習の語を含む区間は替えない
        let registered = [self.w("お", "オ", 560, nil, -3.5), self.w("樫野", "カシノ", 1290, nil, -10, metadata: .isUserRegistered)]
        XCTAssertNil(self.rescued(registered))
        let learned = [self.w("お", "オ", 560, nil, -3.5, metadata: .isLearned), self.w("樫野", "カシノ", 1290, nil, -10)]
        XCTAssertNil(self.rescued(learned))
        // 1 語だけ・読みが短い区間は見ない
        XCTAssertNil(self.rescued([self.w("樫野", "カシノ", 1290, nil, -10)]))
        XCTAssertNil(self.rescued([self.w("お", "オ", 560, nil, -3.5), self.w("樫", "カシ", 1290, nil, -10)]))
    }
}
