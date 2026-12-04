import Foundation
import KanaKanjiConverterModule
@testable import HaniWordLearning
import XCTest

/// iPad の学習の守りの入口 (HaniWordLearningGuard) の試験。例は自作 (難読語の例は配る表 homophone_words.tsv の行)
final class HaniWordLearningGuardTests: XCTestCase {
    private func element(_ word: String, _ ruby: String, _ metadata: DicdataElementMetadata = []) -> DicdataElement {
        DicdataElement(word: word, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: -10, metadata: metadata)
    }

    private func candidate(_ data: DicdataElement...) -> Candidate {
        Candidate(text: data.map(\.word).joined(), value: -10, composingCount: .surfaceCount(data.map(\.ruby).joined().count),
                  lastMid: MIDData.一般.mid, data: data)
    }

    private func waitForTables() {
        HaniWordLearningGuard.install()
        let deadline = Date().addingTimeInterval(60)
        while !HaniWordLearningGuard.isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(HaniWordLearningGuard.isReady)
    }

    func testBundledTablesAreReadAndRiskyElementsAreKeptOut() throws {
        waitForTables()
        let guard_ = try XCTUnwrap(DicdataStore.learnedElementGuard)
        let notInDictionary: (String, String) -> Bool = { _, _ in false }
        // (A) 助詞の読みの 1 語
        XCTAssertTrue(guard_(element("賀", "ガ", .isLearned), notInDictionary))
        XCTAssertFalse(guard_(element("が", "ガ", .isLearned), notInDictionary))
        // (B) 難読語の一覧のまれな側 (しこう: 歯垢。勝つ語は 思考)。勝つ語は危なくない
        XCTAssertTrue(guard_(element("歯垢", "シコウ", .isLearned), notInDictionary))
        XCTAssertFalse(guard_(element("思考", "シコウ", .isLearned), notInDictionary))
        // (C) 辞書の 1 語 ＋ 助詞の読みの 1 字の漢字
        let dictionary: (String, String) -> Bool = { ruby, word in ruby == "コウエン" && word == "公園" }
        XCTAssertTrue(guard_(element("公園賀", "コウエンガ", .isLearned), dictionary))
    }

    func testPasswordLikeCommitIsNotLearned() {
        waitForTables()
        XCTAssertFalse(HaniWordLearningGuard.admit(candidate(element("Kumo2468", "Kumo2468"))))
        XCTAssertFalse(HaniWordLearningGuard.admit(candidate(element("うみ", "ウミ"), element("x#77", "x#77"))))
        XCTAssertTrue(HaniWordLearningGuard.admit(candidate(element("海辺", "ウミベ"), element("で", "デ"))))
        XCTAssertFalse(HaniWordLearningGuard.admitPrediction(previousText: "pass", predictionText: "word2468"))
        XCTAssertTrue(HaniWordLearningGuard.admitPrediction(previousText: "海辺で", predictionText: "遊ぶ"))
    }

    func testSymbolsAndNumbersNeedThreeSelections() {
        waitForTables()
        iPadLearningAdmission.reset()
        // かなの読みから選んだ記号だけの語
        let mark = candidate(element("※", "コメジルシ"))
        XCTAssertEqual((1 ... 6).map { _ in HaniWordLearningGuard.admit(mark) }, [false, false, true, false, false, true])
        // 数字の書き方
        let number = candidate(element("五本", "5ホン"))
        XCTAssertEqual((1 ... 3).map { _ in HaniWordLearningGuard.admit(number) }, [false, false, true])
        // 読みが記号だけなら覚えない
        let arrow = candidate(element("⇒", "→"))
        XCTAssertEqual((1 ... 4).map { _ in HaniWordLearningGuard.admit(arrow) }, [false, false, false, false])
    }

    /// 学習の守りで外した学習の語は、一覧の 2 番目に上がる (1 番目は変えない)
    func testDroppedLearnedWordComesSecondInTheList() throws {
        waitForTables()
        HaniWordLearningGuard.forgetDroppedLearned()
        let guard_ = try XCTUnwrap(DicdataStore.learnedElementGuard)
        let list = ["思考を", "試行を", "嗜好を", "歯垢を"].map { candidate(element($0, "シコウヲ")) }
        // まだ外していなければそのまま
        XCTAssertEqual(HaniWordLearningGuard.promotingDroppedLearnedCandidates(list, reading: "しこうを").map(\.text), ["思考を", "試行を", "嗜好を", "歯垢を"])
        // 学習の 歯垢 を外す (難読語の一覧のまれな側) と、歯垢 で始まる候補が 2 番目に
        XCTAssertTrue(guard_(element("歯垢", "シコウ", .isLearned), { _, _ in false }))
        XCTAssertEqual(HaniWordLearningGuard.promotingDroppedLearnedCandidates(list, reading: "しこうを").map(\.text), ["思考を", "歯垢を", "試行を", "嗜好を"])
        // 2 番目までにあればそのまま、読みの頭が合わなければそのまま
        let near = ["思考を", "歯垢を", "試行を"].map { candidate(element($0, "シコウヲ")) }
        XCTAssertEqual(HaniWordLearningGuard.promotingDroppedLearnedCandidates(near, reading: "しこうを").map(\.text), ["思考を", "歯垢を", "試行を"])
        XCTAssertEqual(HaniWordLearningGuard.promotingDroppedLearnedCandidates(list, reading: "かがく").map(\.text), ["思考を", "試行を", "嗜好を", "歯垢を"])
        // 学習を忘れたら上げない
        HaniWordLearningGuard.forgetDroppedLearned()
        XCTAssertEqual(HaniWordLearningGuard.promotingDroppedLearnedCandidates(list, reading: "しこうを").map(\.text), ["思考を", "試行を", "嗜好を", "歯垢を"])
    }

    func testUserRegisteredWordsAreMarkedAndNotLearned() {
        waitForTables()
        let marked = HaniWordLearningGuard.markingUserRegistered([element("青空堂", "アオゾラドウ", .isFromUserDictionary)])
        XCTAssertEqual(marked.first?.metadata.contains(.isUserRegistered), true)
        XCTAssertEqual(marked.first?.metadata.contains(.isFromUserDictionary), true)
        XCTAssertFalse(HaniWordLearningGuard.admit(candidate(marked[0], element("で", "デ"))))
    }
}
