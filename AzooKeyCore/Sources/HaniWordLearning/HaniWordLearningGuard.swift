import Foundation
import KanaKanjiConverterModule

// HaniWord (iPad): 学習の守り。
// Windows 版の変換サーバーの learn_guard.swift・learning_admission.swift (FromWindows/ に手を加えずに写したもの) を、
// iPad のキーボードの確定の通り道 (Keyboard/Display/InputManager.swift) から呼ぶための入口。
// Windows 版で変換サーバーがしていること (起動のときの installLearnGuard と、確定のときの learn_segments・learnOne の
// looksLikeSecret・learningAdmission) を、ここで同じ決まりでする。

/// Windows 版の試験用のつまみ (AZK_*)。iPad では読まない (Windows 版の配る版と同じく空)
let devEnvironment: [String: String] = [:]

/// Windows 版の learn_segments と同じ、記号・数字を 3 回選んで 1 回覚えるための数え (Windows 版の learningAdmission)。
/// 確定の通り道は主のスレッドだが、試験からも呼べるように鍵で守る
final class LearningAdmissionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var admission = ConservativeLearningAdmission()
    func admit(reading: String, text: String, symbolWord: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return admission.admit(reading: reading, text: text, symbolWord: symbolWord)
    }
    func reset() {
        lock.lock(); defer { lock.unlock() }
        admission = ConservativeLearningAdmission()
    }
}

let iPadLearningAdmission = LearningAdmissionCounter()

public enum HaniWordLearningGuard {
    /// 表の置き場 (難読語の一覧・表記ゆれの組)。バンドルの Tables
    static var tablesDirectory: URL? {
        #if HANIWORD_TABLES_FROM_ENV
        // Linux での試験 (LocalPackages/HaniWordLearningLinux) は、表の置き場を環境変数で渡す
        ProcessInfo.processInfo.environment["HANIWORD_LEARNING_TABLES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        Bundle.module.url(forResource: "Tables", withExtension: nil)
        #endif
    }

    /// 学習の守りを変換器に置き、表を裏で読み始める (Windows 版の installLearnGuard と同じ)。何度呼んでもよい (表を読むのは 1 回)。
    /// 守り: 学習の場所から引いた要素のうち、危ない要素 (助詞の読みの 1 字の漢字・まれな難読語・規則賀 型) を格子に入れない。
    /// 表を読み終えるまで (起動のあと少しのあいだ) は、学習の場所の要素を格子に入れない
    public static func install() {
        guard learnGuardEnabled else {
            DicdataStore.learnedElementGuard = nil
            return
        }
        let tables = learnGuardTables
        let dropped = learnGuardDropped
        DicdataStore.learnedElementGuard = { element, inDictionary in
            let (rare, hyouki) = tables.lookup()
            guard rare != nil else { return true }
            let risky = isRiskyLearnedElement(word: element.word, ruby: element.ruby, rare: rare, hyouki: hyouki, inDictionary: inDictionary)
            if risky { dropped.note(ruby: element.ruby, word: element.word) }
            return risky
        }
        _ = Self.startLoadingTables
    }

    private static let startLoadingTables: Void = {
        let directory = HaniWordLearningGuard.tablesDirectory
        DispatchQueue.global(qos: .utility).async {
            let hyoukiText = directory.flatMap { try? String(contentsOf: $0.appendingPathComponent("hyouki_groups_cols1-4.tsv"), encoding: .utf8) }
            let homophoneText = directory.flatMap { try? String(contentsOf: $0.appendingPathComponent("homophone_words.tsv"), encoding: .utf8) }
            let hyouki = parseLearnGuardHyoukiAll(hyoukiText)
            let rare = parseLearnGuardRare(homophoneText, hyoukiGroups: hyouki.groups)
            learnGuardTables.set(rare: rare, hyouki: hyouki.words)
        }
    }()

    /// 表を読み終えたか
    public static var isReady: Bool {
        !learnGuardEnabled || learnGuardTables.loaded
    }

    /// 表を読み終えた直後の 1 回だけ真 (Windows 版の refreshAfterLearnGuardLoaded と同じく、読み終える前に作った変換の格子を 1 回捨てるため。
    /// 読み終える前は学習の場所の要素を入れずに作った格子なので、そのまま使い回すと学習が効かないまま残る)
    public static func consumeTablesJustLoaded() -> Bool {
        learnGuardEnabled && learnGuardTables.consumeJustLoaded()
    }

    /// 確定した候補を覚えてよいか (Windows 版の learn_segments・learnOne と同じ決まり)。偽なら学習に書かない
    /// - 表を読み終える前の確定は覚えない (Windows 版の learnGuardReady)
    /// - パスワードらしい形 (looksLikeSecret) の確定は覚えない
    /// - 利用者が登録した語 (isUserRegistered) を含む候補は覚えない (登録した語は学習しなくても出る。登録を消したら出なくなるように)
    /// - 記号だけの読みの確定は覚えない。かなの読みから選んだ記号だけの語 (かっこ → ()) と数字の書き方 (3こ → 三個) は、
    ///   同じ組を 3 回選んで 1 回覚える (ConservativeLearningAdmission)
    public static func admit(_ candidate: Candidate) -> Bool {
        guard self.isReady else { return false }
        let text = candidate.text
        let reading = learnGuardHiragana(candidate.data.map(\.ruby).joined())
        if reading.isEmpty || text.isEmpty || looksLikeSecret(text) {
            return false
        }
        if candidate.data.contains(where: { $0.metadata.contains(.isUserRegistered) }) {
            return false
        }
        return iPadLearningAdmission.admit(reading: reading, text: text, symbolWord: candidate.data.contains(where: isSymbolOnlyElement))
    }

    /// 確定のあとの予測変換 (次の語) を選んだときに、前の候補とつないで覚えてよいか。パスワードらしい形なら覚えない
    public static func admitPrediction(previousText: String, predictionText: String) -> Bool {
        guard self.isReady else { return false }
        return !looksLikeSecret(previousText) && !looksLikeSecret(predictionText) && !looksLikeSecret(previousText + predictionText)
    }

    /// 学習の守りで格子に入れなかった学習の語 (まれな難読語・助詞の読みの 1 字の漢字) を、候補の一覧の 2 番目に上げる (1 番目は変えない)。
    /// Windows 版の droppedLearnedForList ＋ promotingDroppedLearned と同じ (覚えたのにどこにも見えないと「学習が効かない」と見えるため)。
    /// reading は打った読み (ひらがな)。その頭に合う外した語で始まる候補が 3 番目より後ろにあれば 2 番目へ (2 番目までにあればそのまま)
    public static func promotingDroppedLearnedCandidates(_ candidates: [Candidate], reading: String) -> [Candidate] {
        guard learnGuardEnabled, candidates.count > 2 else { return candidates }
        let dropped = learnGuardDropped.words(matching: hiraganaToKatakana(reading))
        guard !dropped.isEmpty else { return candidates }
        let texts = candidates.map(\.text)
        let promoted = promotingDroppedLearned(texts, dropped: dropped)
        guard promoted != texts, promoted.count > 1,
              let from = candidates.indices.first(where: { $0 >= 2 && candidates[$0].text == promoted[1] }) else {
            return candidates
        }
        var result = candidates
        let moved = result.remove(at: from)
        result.insert(moved, at: 1)
        return result
    }

    /// 学習を忘れたとき、外した学習の語の覚え (一覧の 2 番目に上げる語) も消す (Windows 版は学習をまっさらにしたときに消す)
    public static func forgetDroppedLearned() {
        learnGuardDropped.clear()
    }

    /// iPad の OS のユーザ辞書 (テキスト置換) と連絡先の名前は、利用者が登録した語として扱う (Windows 版の単語登録の語と同じ印 isUserRegistered)。
    /// Zenzai は先頭のトークンを学習した語と同じ優先 (×3) で判断し、2 つ目以降は表記どおり通す。登録した語を含む確定は学習に書かない
    public static func markingUserRegistered(_ dicdata: [DicdataElement]) -> [DicdataElement] {
        dicdata.map {
            var element = $0
            element.metadata.insert(.isUserRegistered)
            return element
        }
    }
}

public extension HaniWordLearningGuard {
    /// 覚えない確定の代わりに変換器へ渡す、学習しない候補 (語を持たない)。変換器が「前の確定の最後の語」を忘れるので、
    /// 覚えない確定を飛び越して、その前の確定と次の確定をつないで覚えることがない
    static func notLearned(_ candidate: Candidate) -> Candidate {
        Candidate(text: candidate.text, value: candidate.value, composingCount: candidate.composingCount, lastMid: candidate.lastMid,
                  data: [], actions: candidate.actions, inputable: candidate.inputable, isLearningTarget: false)
    }
}
