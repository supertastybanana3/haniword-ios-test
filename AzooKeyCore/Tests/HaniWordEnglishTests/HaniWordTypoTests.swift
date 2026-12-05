//
//  HaniWordTypoTests.swift
//  HaniWord: 隣のキーの打ち間違いの候補 (HaniWordTypo) と、利用者の打鍵への合わせ (HaniWordTouchAdaptation) を確かめる。
//  変換は実機と同じ既定の辞書 (Zenzai なし)。例はみな自作の語
//

import Foundation
@testable import HaniWordEnglish
import KanaKanjiConverterModuleWithDefaultDictionary
import XCTest

// MainActor の物は使わない (Linux の XCTest は @MainActor の試験のクラスを見つけ出せず落ちる。HaniWordEnglish/linux で同じファイルを流す)
final class HaniWordTypoTests: XCTestCase {
    private static func options() -> ConvertRequestOptions {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_tests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ConvertRequestOptions(
            N_best: 10,
            requireJapanesePrediction: .autoMix,
            requireEnglishPrediction: .autoMix,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true,
            fullWidthRomanCandidate: true,
            halfWidthKanaCandidate: true,
            learningType: .nothing,
            maxMemoryCount: 0,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            // キーボードで替えた列を変換するときと同じく、変換器の別の打ち間違いの直しは使わない
            typoCorrectionMode: .disabled,
            metadata: .init(versionString: "HaniWord tests")
        )
    }

    /// 打った列のうち index の打鍵だけ、隣のキー toward の側へ amount (キーの幅・高さの単位) ずれた所を押した、という位置の並び
    private func touches(_ typed: String, index: Int, toward neighbor: Character, amount: Double) -> [HaniWordTouchPoint?] {
        let characters = Array(typed)
        var result: [HaniWordTouchPoint?] = characters.map { _ in HaniWordTouchPoint.zero }
        if let offset = HaniWordKeyLayout.offset(from: characters[index], to: neighbor) {
            let length = (offset.dx * offset.dx + offset.dy * offset.dy).squareRoot()
            result[index] = HaniWordTouchPoint(dx: offset.dx / length * amount, dy: offset.dy / length * amount)
        }
        return result
    }

    func testNeighborKeys() {
        let o = HaniWordKeyLayout.neighbors(of: "o")
        XCTAssertEqual(Set(o), ["i", "p", "k", "l"], "\(o)")
        XCTAssertEqual(Set(HaniWordKeyLayout.neighbors(of: "p")), ["o", "l"])
        XCTAssertEqual(Set(HaniWordKeyLayout.neighbors(of: "g")), ["f", "h", "t", "y", "v", "b"])
        XCTAssertEqual(Set(HaniWordKeyLayout.neighbors(of: "q")), ["w", "a"])
        // 横の隣は 2 列 × 0.589 = 1.178 (キーの幅の単位)
        let op = HaniWordKeyLayout.offset(from: "o", to: "p")
        XCTAssertEqual(op?.dx ?? 0, 1.178, accuracy: 0.001)
        XCTAssertEqual(op?.dy ?? 1, 0, accuracy: 0.001)
    }

    func testSpatialLikelihood() throws {
        let model = HaniWordSpatialModel.standard(landscape: false)
        // o と p の境目を押したら、どちらのつもりも同じ確からしさ
        let border = try XCTUnwrap(model.logLikelihoodRatio(key: "o", other: "p", touch: HaniWordTouchPoint(dx: 0.589, dy: 0)))
        XCTAssertEqual(border, 0, accuracy: 1e-9)
        // 真ん中を押したら、隣のつもりだった確からしさは低い (σ 0.35 で 1.178² / (2 × 0.35²) = 5.66)
        let center = try XCTUnwrap(model.logLikelihoodRatio(key: "o", other: "p", touch: .zero))
        XCTAssertEqual(center, -5.664, accuracy: 0.01)
        // 位置が分からなければ真ん中とみなす。隣でないキーは nil
        XCTAssertEqual(model.logLikelihoodRatio(key: "o", other: "p", touch: nil) ?? 0, center, accuracy: 1e-9)
        XCTAssertNil(model.logLikelihoodRatio(key: "o", other: "a", touch: .zero))
        // 利用者の p の平均のずれが o の側 (左) なら、境目の打鍵は p のつもりだった側に寄る
        let biased = HaniWordSpatialModel.standard(landscape: false, bias: ["p": HaniWordTouchPoint(dx: -0.25, dy: 0)])
        let toP = try XCTUnwrap(biased.logLikelihoodRatio(key: "o", other: "p", touch: HaniWordTouchPoint(dx: 0.5, dy: 0)))
        let unbiased = try XCTUnwrap(model.logLikelihoodRatio(key: "o", other: "p", touch: HaniWordTouchPoint(dx: 0.5, dy: 0)))
        XCTAssertGreaterThan(toP, unbiased)
        // 横は σ が小さい分、真ん中の打鍵で隣を疑う点はもっと低い
        let landscape = HaniWordSpatialModel.standard(landscape: true)
        XCTAssertLessThan(try XCTUnwrap(landscape.logLikelihoodRatio(key: "o", other: "p", touch: .zero)), center)
    }

    func testAlternativesPreferReadableAndNearTouches() {
        let model = HaniWordSpatialModel.standard(landscape: false)
        // 全部読める列でも、まれな並び (じぇ) が無くなる替え方を先に。真ん中を押していても候補に入る
        XCTAssertEqual(HaniWordTypo.rareCount("tojei"), 1)
        XCTAssertEqual(HaniWordTypo.rareCount("tokei"), 0)
        let rare = HaniWordTypo.alternatives(typed: "tojei", touches: [], model: model)
        XCTAssertTrue(rare.contains { $0.typed == "tokei" }, "\(rare.map(\.typed))")
        XCTAssertGreaterThan(rare.first?.rareGain ?? 0, 0)
        XCTAssertLessThanOrEqual(rare.count, HaniWordTypo.maxAlternativesWithRare + HaniWordTypo.maxSwapExtras)
        // 入れ替えの型
        let swaps = HaniWordTypo.alternatives(typed: "kiasha", touches: [], model: model, limit: 40)
        XCTAssertTrue(swaps.contains { $0.typed == "kaisha" && $0.kind == .swap }, "\(swaps.map(\.typed))")
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "tatenomo", touches: [], model: model, limit: 40).contains { $0.typed == "tatemono" && $0.kind == .headSwap })
        // 同じ指の組 (k と i) は入れ替えない。っ・ん をはさんだかなは続かない
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "kita", touches: [], model: model, limit: 40).contains { $0.typed == "ikta" })
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "kanka", touches: [], model: model, limit: 40).contains { $0.kind == .headSwap })
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "kakka", touches: [], model: model, limit: 40).contains { $0.kind == .headSwap })
        // 2 字の頭 (sh など) は入れ替えた列がそのまま読めるときだけ
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "shiki", touches: [], model: model, limit: 40).contains { $0.typed == "kishi" })
        // 左右をまたぐ組は同じ手の組より軽い
        XCTAssertEqual(swaps.first { $0.typed == "kaisha" }?.spatial, HaniWordTypo.swapWeight)
        // - のキーはふつうの入力と同じく ー に。替えた列にも - を残さず、- を相手にしない
        XCTAssertEqual(HaniWordTypo.romanReading("ke-ki"), "けーき")
        XCTAssertEqual(HaniWordTypo.romanReading("2-3"), "2-3")
        let long = HaniWordTypo.alternatives(typed: "ke-ku", touches: [], model: model, limit: 40)
        XCTAssertFalse(long.isEmpty)
        XCTAssertTrue(long.allSatisfy { !HaniWordTypo.romanReading($0.typed).contains("-") }, "\(long.map(\.typed))")
        XCTAssertFalse(long.contains { $0.to == "-" || $0.from == "-" })
        // ぢ もまれな並び
        XCTAssertEqual(HaniWordTypo.rareCount("hanadi"), 1)
        // まれな並びの無い列は今までどおり 4 つまで
        XCTAssertLessThanOrEqual(HaniWordTypo.alternatives(typed: "tokei", touches: [], model: model).count, HaniWordTypo.maxAlternatives + HaniWordTypo.maxSwapExtras)
        // 置き換えに押し出されず、入れ替えの型も比べる
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "tatenomo", touches: [], model: model).contains { $0.typed == "tatemono" })
        // 位置が無くても、読めない並び (kp) が読めるようになる替え方 (p → o) が先
        let plain = HaniWordTypo.alternatives(typed: "kpre", touches: [], model: model)
        XCTAssertEqual(plain.first?.typed, "kore", "\(plain.map(\.typed))")
        XCTAssertLessThanOrEqual(plain.count, HaniWordTypo.maxAlternatives + HaniWordTypo.maxSwapExtras)
        // 読める並びどうしでは、境目に近い打鍵の替え方が先
        let touched = HaniWordTypo.alternatives(typed: "sakuta", touches: self.touches("sakuta", index: 4, toward: "r", amount: 0.5), model: model)
        XCTAssertEqual(touched.first?.typed, "sakura", "\(touched.map { "\($0.typed) \($0.spatial)" })")
    }

    func testTypoCandidatesWithConverter() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        func convert(_ keys: String) -> Candidate? {
            // キーボードで替えた列を変換するときと同じ形で (- のキーは ー)
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let model = HaniWordSpatialModel.standard(landscape: false)
        // (打った列, 押し外した打鍵の位置, 隣のキー, 境目へのずれ, 期待する読み (nil は混ぜない))
        let cases: [(String, Int, Character, Double, String?)] = [
            // o のつもりで p (読めない並び)
            ("kpre", 1, "o", 0.45, "コレ"),
            ("tpmodachi", 1, "o", 0.45, "トモダチ"),
            ("nihpngo", 3, "o", 0.45, "ニホンゴ"),
            // p のつもりで o (読める並び)
            ("kiopu", 2, "p", 0.45, "キップ"),
            // o・p 以外の隣
            ("gakkoi", 5, "u", 0.45, "ガッコウ"),
            ("watashu", 6, "i", 0.45, "ワタシ"),
            // 外来語の語末の u を真下の j に (読めない並び mj が消える j → u が、j → i より先。変換器の別の直しを重ねた候補は使わない)
            ("doramj", 5, "u", 0.0, "ドラム"),
            ("kurabj", 5, "u", 0.3, "クラブ"),
            // 全部読めるが日本語にまれな並び (じぇ) がある: その所を替える替え方を先に比べる
            ("tojei", 2, "k", 0.2, "トケイ"),
            ("jeikaku", 0, "k", 0.2, "ケイカク"),
            // 入れ替えの型: 隣どうしの 2 字 (ia → ai、左右の手をまたぐ組)・同じ段の続く 2 つのかなの頭の字 (のも → もの)
            ("kiasha", 1, "u", 0.0, "カイシャ"),
            ("tatenomo", 4, "m", 0.0, "タテモノ"),
            // ー を含む語: 候補に - が出ない (けーく → ケーキ。け-じ は ケージ と読めるので使わない)
            ("ke-ku", 4, "i", 0.45, "ケーキ"),
            // 正しく打った列は入れ替えない
            ("kaisha", 1, "u", 0.0, nil),
            ("tatemono", 4, "n", 0.0, nil),
            // 正しく打った外来語のまれな並びは替えない
            ("jetto", 0, "k", 0.0, nil),
            ("purojekuto", 4, "k", 0.0, nil),
            // 打った読みもふつうに読める語なら (さくた: 咲太)、隣のキーの読み (さくら) の点が十分に高くないと混ぜない
            ("sakuta", 4, "r", 0.45, nil),
            // 打ち間違いでない語 (真ん中を押した) は混ぜない
            ("sora", 1, "p", 0.0, nil),
            ("kokoro", 3, "p", 0.0, nil),
            ("sushi", 1, "y", 0.0, nil),
            ("asita", 2, "d", 0.0, nil),
        ]
        var mismatches: [String] = []
        for (typed, index, neighbor, amount, expected) in cases {
            let started = Date()
            let alternatives = HaniWordTypo.alternatives(typed: typed, touches: self.touches(typed, index: index, toward: neighbor, amount: amount), model: model)
            let choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let base = convert(typed)
            print("HANIWORD_TYPO \(typed) base=\(base?.text ?? "-")(\(base.map { Double($0.value) } ?? 0)) alternatives=\(alternatives.map { "\($0.typed):\(String(format: "%.1f", $0.spatial)):\($0.readableGain)" }) -> \(choice.map { "\($0.alternative.typed) \($0.candidate.text) conv=\(String(format: "%.1f", $0.conversionGain)) gain=\(String(format: "%.1f", $0.gain))" } ?? "nil") \(elapsed)ms")
            let reading = choice.map { HaniWordCandidates.reading(of: $0.candidate) }
            if reading != expected {
                mismatches.append("\(typed): \(reading ?? "nil") (期待 \(expected ?? "nil"))")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, mismatches.joined(separator: "\n"))
    }

    /// 1 打抜けた打ち方: 読めずに残った字の後ろに 1 字足して全部読める替え方だけ。読める列・最後の字・足してはいけない所には足さない
    func testInsertionAlternatives() {
        let model = HaniWordSpatialModel.standard(landscape: false)
        let added = HaniWordTypo.alternatives(typed: "hnabitaikai", touches: [], model: model, insertion: true).filter { $0.kind == .insertion }
        XCTAssertEqual(added.map(\.typed), ["hanabitaikai", "hinabitaikai", "hunabitaikai", "henabitaikai", "honabitaikai"])
        XCTAssertTrue(added.allSatisfy { $0.index == 1 && $0.readableGain == 1 })
        // 切っていれば足さない・読める列には足さない
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "hnabitaikai", touches: [], model: model).allSatisfy { $0.kind != .insertion })
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "hanabitaikai", touches: [], model: model, insertion: true).allSatisfy { $0.kind != .insertion })
        // 足してはいけない所 (英字に決まった字) の後ろには足さない
        let masked = [false] + Array(repeating: true, count: 10)
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "hnabitaikai", touches: [], model: model, insertion: true, insertable: masked).allSatisfy { $0.kind != .insertion })
        // 読めない所が 2 か所 (1 つ足しても残る)・最後の字 (打ちかけ) には足さない
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "hnabtaikai", touches: [], model: model, insertion: true).allSatisfy { $0.kind != .insertion })
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "renkonk", touches: [], model: model, insertion: true).allSatisfy { $0.kind != .insertion })
        // 比べる数は合わせて 8 つまで
        XCTAssertLessThanOrEqual(HaniWordTypo.alternatives(typed: "hnabitaikai", touches: [], model: model, insertion: true).count, HaniWordTypo.maxTotalAlternatives)
    }

    /// 1 打抜けた打ち方を辞書で比べる: 自作の語と句 (正しい打ち方から a・i・u・e・o を 1 つ抜いて読めない並びになる形を全部。
    /// 最後の字を抜いた形は打ちかけと同じなので除く)。1 字足す型で違う語に直すことは無い。正しく打った列では替え方が増えない
    func testInsertionWithConverter() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        func convert(_ keys: String) -> Candidate? {
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let model = HaniWordSpatialModel.standard(landscape: false)
        let words: [(String, String)] = [
            ("yuubinkyoku", "ユウビンキョク"), ("reizouko", "レイゾウコ"), ("kabocha", "カボチャ"), ("dokodemo", "ドコデモ"),
            ("hanabitaikai", "ハナビタイカイ"), ("kamakirinotamago", "カマキリノタマゴ"), ("yasainosarada", "ヤサイノサラダ"),
            ("reizoukonoue", "レイゾウコノウエ"), ("hikoukigumo", "ヒコウキグモ"), ("yuubinkyokumade", "ユウビンキョクマデ"), ("hotarugari", "ホタルガリ"),
            ("momijigari", "モミジガリ"), ("kagamibiraki", "カガミビラキ"), ("tamagoyaki", "タマゴヤキ"), ("kemurinomukou", "ケムリノムコウ"),
            ("mikanbatake", "ミカンバタケ"), ("tenkiyohou", "テンキヨホウ"), ("sakanaya", "サカナヤ"), ("kurumaisu", "クルマイス"),
        ]
        var fixed = 0
        var wrong: [String] = []
        var otherWrong = 0
        var none = 0
        var total = 0
        // 足す字の違う替え方どうしの差 (正しく直る物・違う字を足す物)。差の線を替えたときの数を出すため
        var margins: [(margin: Double, right: Bool)] = []
        // 1 字足す型を使わないとき (前の形) の数: 正しく直る・違う語・出さない
        var before = (fixed: 0, wrong: 0, none: 0)
        var changedCorrect: [String] = []
        for (word, reading) in words {
            // 正しく打った列: 1 字足す替え方は出ず、選ぶ物も前と同じ
            let plain = HaniWordTypo.alternatives(typed: word, touches: [], model: model)
            let withInsertion = HaniWordTypo.alternatives(typed: word, touches: [], model: model, insertion: true)
            if plain.map(\.typed) != withInsertion.map(\.typed) {
                changedCorrect.append(word)
            }
            let characters = Array(word)
            for k in 1 ..< characters.count - 1 where "aiueo".contains(characters[k]) && !"aiueon".contains(characters[k - 1]) {
                var dropped = characters
                dropped.remove(at: k)
                let typed = String(dropped)
                guard HaniWordTypo.leftoverLatinCount(typed) > 0 else {
                    continue
                }
                total += 1
                let alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: model, insertion: true)
                let choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
                let inserted = alternatives.filter { $0.kind == .insertion }.map { a in (a, convert(a.typed)) }
                let values = inserted.map { a, c in "\(a.to):\(c.map { String(format: "%.1f", Double($0.value)) } ?? "-")" }
                let ranked = inserted.compactMap { a, c in c.map { (a, Double($0.value), HaniWordCandidates.reading(of: $0)) } }.sorted { $0.1 > $1.1 }
                if ranked.count >= 2 {
                    margins.append((ranked[0].1 - ranked[1].1, ranked[0].2 == reading))
                }
                let got = choice.map { HaniWordCandidates.reading(of: $0.candidate) }
                let old = HaniWordTypo.choose(original: typed, alternatives: HaniWordTypo.alternatives(typed: typed, touches: [], model: model), convert: convert)
                    .map { HaniWordCandidates.reading(of: $0.candidate) }
                if old == reading {
                    before.fixed += 1
                } else if old != nil {
                    before.wrong += 1
                } else {
                    before.none += 1
                }
                print("HANIWORD_TYPO_INS \(typed) base=\(convert(typed).map { "\($0.text)(\(String(format: "%.1f", Double($0.value))))" } ?? "-") ins=\(values) -> \(choice.map { "\($0.alternative.typed) \($0.candidate.text) \($0.alternative.kind) gain=\(String(format: "%.1f", $0.gain))" } ?? "nil")")
                if got == reading {
                    fixed += 1
                } else if let got, let choice {
                    if choice.alternative.kind == .insertion {
                        wrong.append("\(typed): \(got)")
                    } else {
                        otherWrong += 1
                    }
                } else {
                    none += 1
                }
            }
        }
        print("HANIWORD_TYPO_INS_SUMMARY total=\(total) fixed=\(fixed) wrong_insertion=\(wrong.count) wrong_other=\(otherWrong) none=\(none) before_fixed=\(before.fixed) before_wrong=\(before.wrong) before_none=\(before.none)")
        for line in [2.0, 3.0, 4.0, 6.0, 8.0] {
            print("HANIWORD_TYPO_INS_MARGIN \(line) right=\(margins.filter { $0.margin >= line && $0.right }.count) wrong=\(margins.filter { $0.margin >= line && !$0.right }.count) of=\(margins.count)")
        }
        XCTAssertTrue(changedCorrect.isEmpty, "\(changedCorrect)")
        XCTAssertTrue(wrong.isEmpty, wrong.joined(separator: "\n"))
        XCTAssertGreaterThan(fixed, 0)
    }

    /// 打鍵の間の時間の分布 (作り物): 25% 点以下は足し、75% 点以上は引く。数が足りなければ 0
    func testKeyTiming() {
        let timing = HaniWordKeyTiming(cross: Array(100 ..< 300), same: Array(150 ..< 250))
        XCTAssertEqual(timing.adjustment(milliseconds: 120, crossHands: true), HaniWordKeyTiming.shortBonus)
        XCTAssertEqual(timing.adjustment(milliseconds: 200, crossHands: true), 0)
        XCTAssertEqual(timing.adjustment(milliseconds: 260, crossHands: true), HaniWordKeyTiming.longPenalty)
        // 同じ手の組は数が足りない (100 個)
        XCTAssertEqual(timing.adjustment(milliseconds: 10, crossHands: false), 0)
        XCTAssertEqual(HaniWordKeyTiming.crossHands("k", "a"), true)
        XCTAssertEqual(HaniWordKeyTiming.crossHands("o", "u"), false)
        XCTAssertNil(HaniWordKeyTiming.crossHands("k", "-"))
        // 打鍵の間: 時刻の無い打鍵・字のキーでない打鍵・長すぎる間は除く
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        let times: [Date?] = [t0, t0.addingTimeInterval(0.1), nil, t0.addingTimeInterval(0.5), t0.addingTimeInterval(3.0)]
        let intervals = HaniWordKeyTiming.intervals(typed: "kaiko", times: times)
        XCTAssertEqual(intervals.map(\.milliseconds), [100])
        XCTAssertEqual(intervals.map(\.crossHands), [true])
        // 覚える数は組の別ごとに直近 1000 個まで
        var store = HaniWordTouchAdaptation()
        for i in 0 ..< 1200 {
            store.addInterval(milliseconds: i % 500, crossHands: i % 2 == 0)
        }
        XCTAssertEqual(store.crossIntervals?.count, 600)
        XCTAssertEqual(store.sameIntervals?.count, 600)
        store.addInterval(milliseconds: 5000, crossHands: true)
        XCTAssertEqual(store.crossIntervals?.count, 600)
        // 隣どうしの入れ替えの重さに足す (両方の時刻があるとき)
        let model = HaniWordSpatialModel.standard(landscape: false)
        func gapTimes(_ gap: Double) -> [Date?] {
            (0 ..< 6).map { t0.addingTimeInterval(Double($0) * 0.2 + ($0 >= 2 ? gap - 0.2 : 0)) }
        }
        func swapTiming(_ gap: Double) -> Double? {
            HaniWordTypo.alternatives(typed: "kiasha", touches: [], model: model, times: gapTimes(gap), timing: timing)
                .first { $0.kind == .swap && $0.typed == "kaisha" }?.timing
        }
        XCTAssertEqual(swapTiming(0.12), HaniWordKeyTiming.shortBonus)
        XCTAssertEqual(swapTiming(0.2), 0)
        XCTAssertEqual(swapTiming(0.4), HaniWordKeyTiming.longPenalty)
        // 作り物の変換 (kaisha だけ点が 10.5 高い): 時刻なしでは閾値に届かず、短い間なら出る、長い間なら出ない
        func convert(_ keys: String) -> Candidate? {
            let reading = HaniWordCandidates.katakana(HaniWordTypo.romanReading(keys))
            let value: PValue = keys == "kaisha" ? -10 : -20.5
            return Candidate(text: reading, value: value, composingCount: .inputCount(keys.count), lastMid: 0, data: [DicdataElement(word: reading, ruby: reading, cid: 1285, mid: 0, value: value)])
        }
        func chosen(_ gap: Double?) -> String? {
            let alternatives = gap.map { HaniWordTypo.alternatives(typed: "kiasha", touches: [], model: model, times: gapTimes($0), timing: timing) }
                ?? HaniWordTypo.alternatives(typed: "kiasha", touches: [], model: model)
            return HaniWordTypo.choose(original: "kiasha", alternatives: alternatives, convert: convert)?.alternative.typed
        }
        XCTAssertNil(chosen(nil))
        XCTAssertEqual(chosen(0.12), "kaisha")
        XCTAssertNil(chosen(0.2))
        XCTAssertNil(chosen(0.4))
    }

    /// 打鍵の間の時間と入れ替えの候補: 自作の語の、左右の手をまたぐ隣どうしの 2 字を入れ替えた形を全部、短い間・時刻なし・長い間で比べる。
    /// 短い間で直せる数 ≧ 時刻なし ≧ 長い間。正しく打った列は、どの 2 打鍵の間も短くても候補を出さない
    func testSwapTimingWithConverter() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        func convert(_ keys: String) -> Candidate? {
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let model = HaniWordSpatialModel.standard(landscape: false)
        let timing = HaniWordKeyTiming(cross: Array(100 ..< 300), same: Array(150 ..< 350))
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        // 打鍵の時刻: 字ごとに 220ms (どちらの組の分布でも中ほど)、index と index+1 の間だけ gap
        func times(_ count: Int, index: Int, gap: Double) -> [Date?] {
            var t = t0
            return (0 ..< count).map { k in
                if k > 0 {
                    t = t.addingTimeInterval(k == index + 1 ? gap : 0.22)
                }
                return t
            }
        }
        let words: [(String, String)] = [
            ("yuubinkyoku", "ユウビンキョク"), ("reizouko", "レイゾウコ"), ("kabocha", "カボチャ"), ("dokodemo", "ドコデモ"),
            ("hanabitaikai", "ハナビタイカイ"), ("kamakirinotamago", "カマキリノタマゴ"), ("yasainosarada", "ヤサイノサラダ"),
            ("hikoukigumo", "ヒコウキグモ"), ("hotarugari", "ホタルガリ"), ("momijigari", "モミジガリ"), ("kagamibiraki", "カガミビラキ"),
            ("tamagoyaki", "タマゴヤキ"), ("kemurinomukou", "ケムリノムコウ"), ("mikanbatake", "ミカンバタケ"), ("sakanaya", "サカナヤ"), ("kurumaisu", "クルマイス"),
        ]
        var fixed = ["short": 0, "none": 0, "long": 0]
        var wrong = 0
        var total = 0
        var falseShort: [String] = []
        for (word, reading) in words {
            // 正しく打った列: どの 2 打鍵の間も短い
            let allShort = (0 ..< word.count).map { t0.addingTimeInterval(Double($0) * 0.11) } as [Date?]
            if let choice = HaniWordTypo.choose(original: word, alternatives: HaniWordTypo.alternatives(typed: word, touches: [], model: model, times: allShort, timing: timing), convert: convert) {
                falseShort.append("\(word) → \(choice.alternative.typed)")
            }
            let characters = Array(word)
            for k in 0 ..< characters.count - 1 {
                guard characters[k] != characters[k + 1], HaniWordKeyTiming.crossHands(characters[k], characters[k + 1]) == true else {
                    continue
                }
                var swapped = characters
                swapped.swapAt(k, k + 1)
                let typed = String(swapped)
                total += 1
                var line = "HANIWORD_TYPO_SWAPT \(typed)"
                for (label, gap) in [("short", 0.11), ("none", -1), ("long", 0.4)] as [(String, Double)] {
                    let alternatives = gap < 0
                        ? HaniWordTypo.alternatives(typed: typed, touches: [], model: model)
                        : HaniWordTypo.alternatives(typed: typed, touches: [], model: model, times: times(typed.count, index: k, gap: gap), timing: timing)
                    let choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
                    let got = choice.map { HaniWordCandidates.reading(of: $0.candidate) }
                    if got == reading {
                        fixed[label, default: 0] += 1
                    } else if got != nil, label == "short" {
                        wrong += 1
                    }
                    line += " \(label)=\(choice.map { "\($0.alternative.typed):\(String(format: "%.1f", $0.gain))" } ?? "nil")"
                }
                print(line)
            }
        }
        print("HANIWORD_TYPO_SWAPT_SUMMARY total=\(total) short=\(fixed["short"]!) none=\(fixed["none"]!) long=\(fixed["long"]!) wrong_short=\(wrong) false_short=\(falseShort.count)")
        XCTAssertGreaterThanOrEqual(fixed["short"]!, fixed["none"]!)
        XCTAssertGreaterThanOrEqual(fixed["none"]!, fixed["long"]!)
        XCTAssertEqual(wrong, 0)
        XCTAssertTrue(falseShort.isEmpty, "\(falseShort)")
    }

    /// 替えた字が隣の字と合わさって頭の字の無い音になる替え方 (s → w で す → う、u → i で ゆ → い) は作らない
    func testNoCollapsingAlternatives() {
        let model = HaniWordSpatialModel.standard(landscape: false)
        XCTAssertEqual(HaniWordTypo.collapseCount(Array("mizuokewokawu")), 1)
        XCTAssertEqual(HaniWordTypo.collapseCount(Array("yikidaruma")), 1)
        XCTAssertEqual(HaniWordTypo.collapseCount(Array("kyoukasho")), 0)
        let touched = { (typed: String, index: Int, toward: Character) -> [HaniWordTouchPoint?] in
            var result: [HaniWordTouchPoint?] = Array(typed).map { _ in HaniWordTouchPoint.zero }
            if let o = HaniWordKeyLayout.offset(from: Array(typed)[index], to: toward) {
                let length = (o.dx * o.dx + o.dy * o.dy).squareRoot()
                result[index] = HaniWordTouchPoint(dx: o.dx / length * 0.45, dy: o.dy / length * 0.45)
            }
            return result
        }
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "mizuokewokasu", touches: touched("mizuokewokasu", 11, "w"), model: model).contains { $0.typed == "mizuokewokawu" })
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "yukidaruma", touches: touched("yukidaruma", 1, "i"), model: model).contains { $0.typed == "yikidaruma" })
        // 前の列にもある綴りは替えない理由にしない
        XCTAssertTrue(HaniWordTypo.alternatives(typed: "kawuta", touches: touched("kawuta", 4, "r"), model: model).contains { $0.typed == "kawura" })
    }

    func testMergeKeepsFirstCandidate() {
        func candidate(_ text: String) -> Candidate {
            Candidate(text: text, value: -10, composingCount: .inputCount(4), lastMid: MIDData.一般.mid, data: [DicdataElement(word: text, ruby: "", cid: CIDData.固有名詞.cid, mid: MIDData.一般.mid, value: -10)])
        }
        let list = ["kpre", "Kpre", "KPRE"].map(candidate)
        XCTAssertEqual(HaniWordTypo.merge(list, typo: candidate("これ"))?.map(\.text), ["kpre", "これ", "Kpre", "KPRE"])
        // 後ろにあれば 2 番目へ上げる。1 番目・2 番目と同じなら混ぜない
        XCTAssertEqual(HaniWordTypo.merge(list + [candidate("これ")], typo: candidate("これ"))?.map(\.text), ["kpre", "これ", "Kpre", "KPRE"])
        XCTAssertNil(HaniWordTypo.merge(list, typo: candidate("kpre")))
        XCTAssertNil(HaniWordTypo.merge(list, typo: candidate("Kpre")))
        XCTAssertEqual(HaniWordTypo.merge([], typo: candidate("これ"))?.map(\.text), ["これ"])
    }

    func testTouchAdaptation() throws {
        var adaptation = HaniWordTouchAdaptation()
        // キーに 50 打鍵たまるまでは、そのキーの平均は使わない (全体で 200 打鍵に届くまでは何も使わない)
        for _ in 0 ..< 49 {
            adaptation.add(key: "p", touch: HaniWordTouchPoint(dx: -0.25, dy: 0.1), landscape: false)
        }
        XCTAssertNil(adaptation.bias(landscape: false)["p"])
        adaptation.add(key: "p", touch: HaniWordTouchPoint(dx: -0.25, dy: 0.1), landscape: false)
        let p = try XCTUnwrap(adaptation.bias(landscape: false)["p"])
        XCTAssertEqual(p.dx, -0.25, accuracy: 1e-9)
        XCTAssertEqual(p.dy, 0.1, accuracy: 1e-9)
        // 縦と横は別
        XCTAssertNil(adaptation.bias(landscape: true)["p"])
        // 全体で 200 打鍵たまったら、打鍵の少ないキーは全体の平均
        for _ in 0 ..< 150 {
            adaptation.add(key: "a", touch: HaniWordTouchPoint(dx: 0.05, dy: 0.1), landscape: false)
        }
        let q = try XCTUnwrap(adaptation.bias(landscape: false)["q"])
        XCTAssertEqual(q.dy, 0.1, accuracy: 1e-9)
        // 直近 800 打鍵だけ持つ。キーの外れた位置・字のキーでないものは足さない
        for _ in 0 ..< 900 {
            adaptation.add(key: "e", touch: HaniWordTouchPoint(dx: 0, dy: 0.2), landscape: false)
        }
        adaptation.add(key: "e", touch: HaniWordTouchPoint(dx: 1.0, dy: 0), landscape: false)
        adaptation.add(key: "1", touch: .zero, landscape: false)
        XCTAssertEqual(adaptation.portrait.count, HaniWordTouchAdaptation.window)
        // p の打鍵は窓の外へ出たので、p は全体の平均 (e の 0)
        XCTAssertEqual(adaptation.bias(landscape: false)["p"]?.dx ?? 1, 0, accuracy: 1e-9)
        // 置き場に書いて読み直せる
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_touch_\(UUID().uuidString)", isDirectory: true).appendingPathComponent("touch_adaptation.json")
        adaptation.save(to: url)
        XCTAssertEqual(HaniWordTouchAdaptation.load(from: url), adaptation)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

// 調べ: 隣のキーの置き換えのうち、a・i・u・e・o どうしの置き換え (i と o・u と i) と、置き換えた字が次の字と合わさって読まれない綴り (w の後ろの u など) になる形
final class HaniWordTypoProbeTests: XCTestCase {
    private func convertFunction() -> (String) -> Candidate? {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_probe", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true, learningType: .nothing,
            maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: .empty, specialCandidateProviders: [],
            typoCorrectionMode: .disabled, metadata: .init(versionString: "HaniWord tests")
        )
        return { keys in
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
    }

    /// 替えた列ごとの点 (choose と同じ確かめ: 読みがそのまま合う・英字が残らない)
    private func gains(original: String, alternatives: [HaniWordTypoAlternative], convert: (String) -> Candidate?) -> [(alternative: HaniWordTypoAlternative, gain: Double, text: String)] {
        guard let base = convert(original) else {
            return []
        }
        return alternatives.compactMap { a in
            guard let c = convert(a.typed), c.text != base.text,
                  HaniWordCandidates.reading(of: c) == HaniWordCandidates.katakana(HaniWordTypo.romanReading(a.typed)),
                  !c.text.contains(where: { $0.isASCII && $0.isLetter }) else {
                return nil
            }
            return (a, Double(c.value) - Double(base.value) + a.spatial + a.timing, c.text)
        }
    }

    private static func isCloseKeyPair(_ a: Character, _ b: Character) -> Bool {
        "aiueo".contains(a) && "aiueo".contains(b)
    }

    func testCollapsingSpellings() {
        let convert = self.convertFunction()
        let model = HaniWordSpatialModel.standard(landscape: false)
        // w の後ろの u は う と読まれ、置き換えた字が消える (す → う)
        XCTAssertEqual(HaniWordTypo.romanReading("mizuokewokawu"), "みずおけをかう")
        for typed in ["mizuokewokasu", "hagoitawokasu"] {
            let alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: model)
            let scored = self.gains(original: typed, alternatives: alternatives, convert: convert).sorted { $0.gain > $1.gain }
            let choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
            print("HANIWORD_TYPO_COLLAPSE \(typed) top=\(scored.prefix(4).map { "\($0.alternative.typed):\($0.text):\(String(format: "%.1f", $0.gain))" }) choice=\(choice.map { "\($0.alternative.typed) \($0.candidate.text)" } ?? "nil")")
        }
    }

    func testCloseKeySubstitutions() {
        let convert = self.convertFunction()
        let model = HaniWordSpatialModel.standard(landscape: false)
        let words = [
            "yuubinkyoku", "reizouko", "kabocha", "dokodemo", "hanabitaikai", "kamakirinotamago", "yasainosarada", "hikoukigumo", "hotarugari",
            "momijigari", "kagamibiraki", "tamagoyaki", "kemurinomukou", "mikanbatake", "tenkiyohou", "sakanaya", "kurumaisu", "reizoukonoue",
            "yuubinkyokumade", "kanazuchi", "usagigoya", "mimizuku", "hagoita", "omochaya", "fuurin", "kumadeiti", "yukidaruma", "shimenawa",
            "mizuoke", "kobushi",
        ]
        // (語, 置き換えた位置, 字が 1 字だけのかなか, 正しい列の点, ほかの最良の点〈と型〉)
        var errorRows: [(fix: Double?, other: Double?, lone: Bool)] = []
        var correctRows: [(best: Double?, close: Bool)] = []
        for word in words {
            let characters = Array(word)
            // 正しく打った列 (真ん中を押した): 置き換えのうち点の最良と、それが a・i・u・e・o どうしか
            let scored = self.gains(original: word, alternatives: HaniWordTypo.alternatives(typed: word, touches: [], model: model), convert: convert)
            let best = scored.max { $0.gain < $1.gain }
            correctRows.append((best?.gain, best.map { $0.alternative.kind == .substitution && Self.isCloseKeyPair($0.alternative.from, $0.alternative.to) } ?? false))
            for k in characters.indices {
                for (from, to) in [("o", "i"), ("i", "o"), ("i", "u"), ("u", "i")] as [(Character, Character)] where characters[k] == from {
                    var typedChars = characters
                    typedChars[k] = to
                    let typed = String(typedChars)
                    guard typed != word else {
                        continue
                    }
                    // その打鍵だけ、正しいキーとの境目の手前 (0.45) を押した
                    var touches: [HaniWordTouchPoint?] = typedChars.map { _ in HaniWordTouchPoint.zero }
                    if let o = HaniWordKeyLayout.offset(from: to, to: from) {
                        let length = (o.dx * o.dx + o.dy * o.dy).squareRoot()
                        touches[k] = HaniWordTouchPoint(dx: o.dx / length * 0.45, dy: o.dy / length * 0.45)
                    }
                    let lone = k == 0 || "aiueon".contains(characters[k - 1])
                    let all = self.gains(original: typed, alternatives: HaniWordTypo.alternatives(typed: typed, touches: touches, model: model), convert: convert)
                    let fix = all.first { $0.alternative.typed == word }?.gain
                    let other = all.filter { $0.alternative.typed != word }.map(\.gain).max()
                    errorRows.append((fix, other, lone))
                    // 記録は語の番号と位置だけ (替えた列は出さない)
                    print("HANIWORD_TYPO_CLOSE w\(words.firstIndex(of: word) ?? -1) k\(k) \(from)->\(to) lone=\(lone) fix=\(fix.map { String(format: "%.1f", $0) } ?? "-") other=\(other.map { String(format: "%.1f", $0) } ?? "-")")
                }
            }
        }
        for line in [6.0, 8.0, 10.0, 12.0, 14.0] {
            for excludeLone in [false, true] {
                let rows = errorRows.filter { !excludeLone || !$0.lone }
                let fixed = rows.filter { r in (r.fix ?? -.infinity) >= line && (r.fix ?? -.infinity) >= (r.other ?? -.infinity) }.count
                let wrong = rows.filter { r in (r.other ?? -.infinity) >= line && (r.other ?? -.infinity) > (r.fix ?? -.infinity) }.count
                let falsePositive = correctRows.filter { ($0.best ?? -.infinity) >= line && $0.close }.count
                print("HANIWORD_TYPO_CLOSE_LINE \(line) exclude_lone=\(excludeLone) cases=\(rows.count) fixed=\(fixed) wrong=\(wrong) correct_inputs=\(correctRows.count) close_false=\(falsePositive)")
            }
        }
    }
}
