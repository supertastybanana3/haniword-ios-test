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

    /// 自信が強い直しだけを 1 番目に: 打ったとおりでは読めない字が残り、1 字を隣のキーに替えると読める形。読める打ち方・入れ替え・1 字足す形は 2 番目のまま
    func testConfidentCorrectionLeads() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        func convert(_ keys: String) -> Candidate? {
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let model = HaniWordSpatialModel.standard(landscape: false)
        // (打った列, 押し外した打鍵の位置, 隣のキー, 1 番目に出す直しの読み (nil は出さない))
        let cases: [(String, Int, Character, String?)] = [
            ("takpyakiwotaberu", 3, "o", "タコヤキヲタベル"), ("kyouhagakkpuniiku", 10, "o", "キョウハガッコウニイク"),
            // 直した文の、1 音あたりの変換の点が線に届かない
            ("kpsumosunohana", 1, "o", nil),
            ("kiopu", 2, "p", nil), ("kenkoi", 5, "u", nil), ("niafu", 1, "u", nil),
            ("kosumosunohana", 1, "p", nil), ("takoyakiwotaberu", 3, "p", nil),
        ]
        for (typed, index, neighbor, expected) in cases {
            let alternatives = HaniWordTypo.alternatives(typed: typed, touches: self.touches(typed, index: index, toward: neighbor, amount: 0.45), model: model)
            let choice = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
            print("HANIWORD_LEAD \(typed) gain=\(choice?.gain ?? 0) value=\(choice.map { Double($0.candidate.value) } ?? 0) morae=\(choice.map { HaniWordTypo.moraCount($0.alternative.typed) } ?? 0) \(choice?.confident ?? false)")
            XCTAssertEqual(choice.flatMap { $0.confident ? HaniWordCandidates.reading(of: $0.candidate) : nil }, expected, typed)
            // 時間切れで比べ残しがあれば、自信が強いとはしない
            if expected != nil, alternatives.count > HaniWordTypo.minimumEvaluations {
                let late = HaniWordTypo.choose(original: typed, alternatives: alternatives, deadline: .distantPast, convert: convert)
                XCTAssertNotEqual(late?.confident, true, typed)
            }
        }
    }

    func testMoraCount() {
        for (typed, count) in [("kosumosu", 4), ("kippu", 3), ("kyouto", 3), ("shashinn", 3), ("sinbun", 4), ("konnna", 3), ("xtsu", 1), ("tsuki", 2), ("gwa", 1), ("ke-ki", 3), ("kpre", 1), ("", 0)] {
            XCTAssertEqual(HaniWordTypo.moraCount(typed), count, typed)
        }
    }

    /// 1 番目に直し、2 番目に打ったとおりの字、3 番目に次によい直し。同じ字は 1 回だけ
    func testMergeFirst() {
        func item(_ text: String) -> Candidate {
            Candidate(text: text, value: 0, composingCount: .inputCount(1), lastMid: 0, data: [])
        }
        let list = ["続きの長い候補", "打ったとおり", "ほか", "直し"].map(item)
        let merged = HaniWordTypo.mergeFirst(list, typo: item("直し"), typed: item("打ったとおり"), runnerUp: item("別の直し"))
        XCTAssertEqual(merged?.map(\.text), ["直し", "打ったとおり", "別の直し", "続きの長い候補", "ほか"])
        XCTAssertEqual(HaniWordTypo.mergeFirst(list, typo: item("直し"), typed: nil, runnerUp: nil)?.map(\.text), ["直し", "続きの長い候補", "打ったとおり", "ほか"])
        XCTAssertNil(HaniWordTypo.mergeFirst(list, typo: item("続きの長い候補"), typed: nil, runnerUp: nil))
        // 直した読みのほかの変換があれば、打ち間違えた読みの候補の代わりにそれを並べ、打ったとおりの字と打った英字だけを残す
        let keys = ["続きの長い候補", "打ったとおり", "ほか", "ktp"].map(item)
        let corrected = HaniWordTypo.mergeFirst(keys, typo: item("直し"), typed: item("打ったとおり"), runnerUp: item("別の直し"),
                                                others: ["同音", "打ったとおり", "なおし"].map(item), typedKeys: "ktp")
        XCTAssertEqual(corrected?.map(\.text), ["直し", "打ったとおり", "同音", "なおし", "ktp"])
    }

    /// 自信が強い直しのとき、候補の一覧に並べるのは直した読み全体の変換だけ (打ち間違えた読み・読みの途中まで・続きの予測は入れない)
    func testOtherConversionsKeepTheCorrectedReading() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let composing = HaniWordTypo.composing("asagaoganiwanisaku")
        let results = converter.requestCandidates(composing, options: Self.options()).mainResults
        guard let chosen = HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) else {
            return XCTFail("変換が無い")
        }
        let others = HaniWordTypo.otherConversions(results, reading: composing.convertTarget, chosen: chosen)
        XCTAssertFalse(others.isEmpty)
        XCTAssertLessThan(others.count, results.count)
        XCTAssertTrue(others.allSatisfy { HaniWordCandidates.reading(of: $0) == "アサガオガニワニサク" && $0.text != chosen.text })
        XCTAssertEqual(Set(others.map(\.text)).count, others.count)
        // 直した読みの AI の変換が来たら、それを 1 番目に、辞書の 1 番目とほかの変換をそのうしろに
        let alternative = HaniWordTypoAlternative(typed: "asagaoganiwanisaku", index: 4, from: "p", to: "o", spatial: 0, readableGain: 1)
        var choice = HaniWordTypoChoice(alternative: alternative, candidate: chosen, gain: 20, conversionGain: 20)
        choice.others = others
        choice.unrefined = composing
        func made(_ words: [(String, String)]) -> Candidate {
            Candidate(text: words.map(\.0).joined(), value: 0, composingCount: .inputCount(1), lastMid: 0,
                      data: words.map { DicdataElement(word: $0.0, ruby: $0.1, cid: 0, mid: 0, value: 0) })
        }
        let ai = made([("朝顔が庭に", "アサガオガニワニ"), ("咲く", "サク")])
        let refined = HaniWordTypo.refining(choice, results: [made([("朝顔", "アサガオ")]), ai], reading: composing.convertTarget)
        XCTAssertEqual(refined.candidate.text, "朝顔が庭に咲く")
        XCTAssertEqual(refined.others.map(\.text), [chosen.text] + others.map(\.text))
        XCTAssertNil(refined.unrefined)
        // AI の答えの読みが違えば、辞書の変換のまま
        let kept = HaniWordTypo.refining(choice, results: [made([("朝顔", "アサガオ")])], reading: composing.convertTarget)
        XCTAssertEqual(kept.candidate.text, chosen.text)
        XCTAssertEqual(kept.others.map(\.text), others.map(\.text))
        print("HANIWORD_OTHERS \(chosen.text): \(others.map(\.text).joined(separator: "｜"))")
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
            ("kpsumosu", 1, "o", 0.45, "コスモス"),
            ("takpyaki", 3, "o", 0.45, "タコヤキ"),
            // p のつもりで o (読める並び)
            ("kiopu", 2, "p", 0.45, "キップ"),
            // o・p 以外の隣
            ("kenkoi", 5, "u", 0.45, "ケンコウ"),
            ("nezumu", 5, "i", 0.45, "ネズミ"),
            // 外来語の語末の u を真下の j に (読めない並び mj が消える j → u が、j → i より先。変換器の別の直しを重ねた候補は使わない)
            ("doramj", 5, "u", 0.0, "ドラム"),
            ("kurabj", 5, "u", 0.3, "クラブ"),
            // 全部読めるが日本語にまれな並び (じぇ) がある: その所を替える替え方を先に比べる
            ("sajeru", 2, "k", 0.2, "サケル"),
            ("jeiba", 0, "k", 0.2, "ケイバ"),
            // 入れ替えの型: 隣どうしの 2 字 (ia → ai、左右の手をまたぐ組)・同じ段の続く 2 つのかなの頭の字 (のも → もの)
            ("niafu", 1, "u", 0.0, "ナイフ"),
            ("tatenomo", 4, "m", 0.0, "タテモノ"),
            // ー を含む語: 候補に - が出ない (けーく → ケーキ。け-じ は ケージ と読めるので使わない)
            ("ke-ku", 4, "i", 0.45, "ケーキ"),
            // 正しく打った列は入れ替えない
            ("naifu", 1, "u", 0.0, nil),
            ("tatemono", 4, "n", 0.0, nil),
            // 正しく打った外来語のまれな並びは替えない
            ("jetto", 0, "k", 0.0, nil),
            ("sabujekuto", 4, "k", 0.0, nil),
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

    /// 「直」の候補の列を入力中の字にするとき、、。ー (打った列では , . -) はキーが入れる字に戻す (数字のあとの - と数字の間の . , は半角のまま)。
    /// ・「」 はそのまま。どの替え方の列にも半角の , . - / [ ] が出ない
    func testComposingKeepsJapaneseMarks() {
        XCTAssertEqual(HaniWordTypo.composing("neko,inu.kame-").convertTarget, "ねこ、いぬ。かめー")
        XCTAssertEqual(HaniWordTypo.composing("「neko」・inu").convertTarget, "「ねこ」・いぬ")
        XCTAssertEqual(HaniWordTypo.composing("2.5to1,000to3-4").convertTarget, "2.5と1,000と3-4")
        XCTAssertEqual(HaniWordTypo.composing("2,").convertTarget, "2、")
        let model = HaniWordSpatialModel.standard(landscape: false)
        for typed in ["neko,inu.kame-", "「nko」・inu,", "kme,ntoki."] {
            let alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: model, limit: 200, insertion: true, punctuation: true)
            XCTAssertFalse(alternatives.isEmpty, typed)
            for alternative in alternatives {
                let target = HaniWordTypo.composing(alternative.typed).convertTarget
                XCTAssertFalse(target.contains { ",.-/[]".contains($0) }, "\(alternative.typed) \(target)")
            }
        }
    }

    /// 1 字足してよい所の印: 英字に決まった字は、そのまとまりが知っている英字の語のときだけ足さない。字でない要素には足さない
    func testInsertableMaskKeepsKnownLatinWords() {
        let elements: [(character: Character?, directLatin: Bool)] = Array("abcxyzde").enumerated().map { ($0.element, (3 ... 5).contains($0.offset)) }
        var asked: [String] = []
        XCTAssertEqual(HaniWordTypo.insertableMask(elements, known: { asked.append($0); return true }), [true, true, true, false, false, false, true, true])
        XCTAssertEqual(asked, ["xyz"])
        XCTAssertEqual(HaniWordTypo.insertableMask(elements, known: { _ in false }), Array(repeating: true, count: 8))
        XCTAssertEqual(HaniWordTypo.insertableMask([(nil, false), ("a", false)], known: { _ in true }), [false, true])
    }

    /// 読めない所を置き換えで直した替え方の 2 番目との差の決まり: 差が readableMargin より小さければ選ばない (決まりを渡さなければ今までどおり)
    func testReadableMarginNeedsAClearWinner() {
        func candidate(_ text: String, _ ruby: String, _ value: PValue) -> Candidate {
            Candidate(text: text, value: value, composingCount: .inputCount(4), lastMid: MIDData.一般.mid,
                      data: [DicdataElement(word: text, ruby: ruby, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: value)])
        }
        func alternative(_ typed: String, _ to: Character) -> HaniWordTypoAlternative {
            HaniWordTypoAlternative(typed: typed, index: 3, from: "z", to: to, spatial: 0, readableGain: 1)
        }
        let alternatives = [alternative("kaka", "a"), alternative("kaku", "u")]
        func convert(close: Bool) -> (String) -> Candidate? {
            { keys in
                if keys == "kaka" {
                    return candidate("可可", "カカ", -10)
                }
                if keys == "kaku" {
                    return candidate("各", "カク", close ? -12 : -20)
                }
                return candidate("かkz", "カkz", -40)
            }
        }
        XCTAssertEqual(HaniWordTypo.choose(original: "kakz", alternatives: alternatives, convert: convert(close: true))?.alternative.typed, "kaka")
        XCTAssertNil(HaniWordTypo.choose(original: "kakz", alternatives: alternatives, readableMargin: 6, convert: convert(close: true)))
        XCTAssertEqual(HaniWordTypo.choose(original: "kakz", alternatives: alternatives, readableMargin: 6, convert: convert(close: false))?.alternative.typed, "kaka")
    }

    /// 表の英単語に決まった所の印と、その所の字を替える替え方を除く形 (1 字足す型はそのまま)
    func testProtectedLatinLetters() {
        let elements: [(character: Character?, directLatin: Bool)] = Array("abcxyzde").enumerated().map { ($0.element, (3 ... 5).contains($0.offset)) }
        let protected = HaniWordTypo.knownLatinMask(elements, known: { _ in true })
        XCTAssertEqual(protected, [false, false, false, true, true, true, false, false])
        XCTAssertEqual(HaniWordTypo.knownLatinMask(elements, known: { _ in false }), Array(repeating: false, count: 8))
        let alternatives = [
            HaniWordTypoAlternative(typed: "abcxbzde", index: 4, from: "y", to: "b", spatial: 0, readableGain: 0),
            HaniWordTypoAlternative(typed: "abvxyzde", index: 2, from: "c", to: "v", spatial: 0, readableGain: 0),
            HaniWordTypoAlternative(typed: "abcxyzdae", index: 7, from: "e", to: "a", spatial: 0, readableGain: 0, kind: .insertion),
        ]
        XCTAssertEqual(HaniWordTypo.excludingProtected(alternatives, original: "abcxyzde", protected: protected).map(\.typed), ["abvxyzde", "abcxyzdae"])
    }

    /// 打った 、 を隣の字のキー (m・k・l) の押し外しの元にする (頼んだときだけ)
    func testCommaKeyAlternatives() {
        let model = HaniWordSpatialModel.standard(landscape: false)
        XCTAssertEqual(Set(HaniWordKeyLayout.neighbors(of: "、").filter { $0.isLetter }), ["m", "k", "l"])
        // k を 、 と打った列 (数の上限を外して、替え方の全部を見る)
        let typed = "hanabitai、ai"
        let with = HaniWordTypo.alternatives(typed: typed, touches: [], model: model, limit: 200, punctuation: true)
        XCTAssertTrue(with.contains { $0.typed == "hanabitaikai" && $0.from == "、" && $0.to == "k" && $0.kind == .substitution })
        XCTAssertFalse(HaniWordTypo.alternatives(typed: typed, touches: [], model: model, limit: 200).contains { $0.from == "、" })
        // 字のキーを 、 に替える替え方は作らない
        XCTAssertFalse(HaniWordTypo.alternatives(typed: "hanabitaikai", touches: [], model: model, limit: 200, punctuation: true).contains { $0.to == "、" })
    }

    /// 読めずに残った所が 2 か所ある列: 所ごとに 1 字足す替え方の組を全部比べ、確かな物だけ。1 か所なら作らない
    func testPairInsertion() {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let options = Self.options()
        func convert(_ keys: String) -> Candidate? {
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let choice = HaniWordTypo.choosePair(original: "hnabtaikai", convert: convert)
        if choice == nil {
            // 調べ: 1 か所ずつ足した列と、2 か所に足した列の変換 (環境で点が違うとき)
            let vowels = ["a", "i", "u", "e", "o"]
            for v in vowels {
                for typed in ["h" + v + "nabtaikai", "hnab" + v + "taikai"] {
                    let c = convert(typed)
                    print("HANIWORD_PAIR one \(typed) \(c?.text ?? "-") \(c.map { String(Float($0.value)) } ?? "-")")
                }
            }
            for v in vowels {
                for w in vowels {
                    let typed = "h" + v + "nab" + w + "taikai"
                    let c = convert(typed)
                    print("HANIWORD_PAIR two \(typed) \(c?.text ?? "-") \(c.map { String(Float($0.value)) } ?? "-") \(c.map { HaniWordCandidates.reading(of: $0) } ?? "-")")
                }
            }
            let base = convert("hnabtaikai")
            print("HANIWORD_PAIR base \(base?.text ?? "-") \(base.map { String(Float($0.value)) } ?? "-")")
        }
        XCTAssertEqual(choice?.alternative.typed, "hanabitaikai")
        XCTAssertEqual(choice?.alternative.kind, .pair)
        XCTAssertEqual(choice.map { HaniWordCandidates.reading(of: $0.candidate) }, "ハナビタイカイ")
        XCTAssertNil(HaniWordTypo.choosePair(original: "hnabitaikai", convert: convert))
        XCTAssertNil(HaniWordTypo.choosePair(original: "hanabitaikai", convert: convert))
        // 足してはいけない所 (英字に決まった字) の後ろには足さない
        XCTAssertNil(HaniWordTypo.choosePair(original: "hnabtaikai", insertable: [false] + Array(repeating: true, count: 9), convert: convert))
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
        for _ in 0 ..< 50 {
            for key in "aio" {
                adaptation.add(key: key, touch: HaniWordTouchPoint(dx: 0.05, dy: 0.1), landscape: false)
            }
        }
        let q = try XCTUnwrap(adaptation.bias(landscape: false)["q"])
        XCTAssertEqual(q.dy, 0.1, accuracy: 1e-9)
        // キーごとに直近 60 打鍵だけ持つ。キーの外れた位置・字のキーでないものは足さない
        for _ in 0 ..< 900 {
            adaptation.add(key: "e", touch: HaniWordTouchPoint(dx: 0, dy: 0.2), landscape: false)
        }
        adaptation.add(key: "e", touch: HaniWordTouchPoint(dx: 1.0, dy: 0), landscape: false)
        adaptation.add(key: "1", touch: .zero, landscape: false)
        XCTAssertEqual(adaptation.portrait.count, 200 + HaniWordTouchAdaptation.perKeyWindow)
        // ほかのキーをいくら打っても、p の平均は残る
        XCTAssertEqual(adaptation.bias(landscape: false)["p"]?.dx ?? 1, -0.25, accuracy: 1e-9)
        // 混ぜて打っても、キーごとにまとまって並び、打った順は残らない
        var mixed = HaniWordTouchAdaptation()
        for key in "sakanasakana" {
            mixed.add(key: key, touch: .zero, landscape: true)
        }
        XCTAssertEqual(mixed.landscape.map(\.key).joined(), "aaaaaakknnss")
        // 置き場に書いて読み直せる
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_touch_\(UUID().uuidString)", isDirectory: true).appendingPathComponent("touch_adaptation.json")
        adaptation.save(to: url)
        XCTAssertEqual(HaniWordTouchAdaptation.load(from: url), adaptation)
        // 前の版が打った順に書いた記録は、読んだ所でまとめ直す
        var old = HaniWordTouchAdaptation()
        old.portrait = "sakana".map { HaniWordTouchAdaptation.Sample(key: String($0), dx: 0, dy: 0) }
        old.save(to: url)
        XCTAssertEqual(HaniWordTouchAdaptation.load(from: url).portrait.map(\.key).joined(), "aaakns")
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

// 調べ (決まりは数える前にまとめ役に送った): 自作の語の一覧を型で組み合わせた、正しく打った文と打ち間違いで、
// a・i・u・e・o どうしの置き換えの「直」と、、 を m・k・l の押し外しの元にしたときの「直」が出る割合を線ごとに数える。
// 組み合わせた文はどれも作者の資料と 3 つの形 (表記・かなの読み・打つキー) で 7 字の重なりが無い物だけ (番号で持つ)。記録は数だけ
final class HaniWordTypoRateProbeTests: XCTestCase {
    /// 重いので、数えるときだけ true にする
    static let enabled = false
    static let nouns = ["kagami", "hasami", "makura", "houki", "furoshiki", "tebukuro", "suitou", "jouro", "chiritori", "monosashi", "ennpitsu", "keshigomu", "fudebako", "saifu", "megane", "boushi", "kutsushita", "kasa", "nabe", "yakann", "manaita", "kaichou", "shamoji", "otama", "zaru", "fukinn", "tawashi", "sekkenn", "taoru", "haburashi", "yunomi", "kyuusu", "donnburi", "suribachi", "seiro", "fusuma", "shouji", "norenn", "sudare", "uchiwa"]
    static let verbs = ["tsukurotta", "tatannda", "toida", "tsutsunnda", "tsurushita", "fuita", "tabaneta", "shimeraseta", "atatameta", "susuida", "mamotta", "nutta", "migaita", "hoshita", "narabeta"]
    static let places = ["daidokoro", "genkann", "monooki", "senmennjo", "ennbaku", "naya", "doma", "rouka"]
    static let correct: [[Int]] = [[0, 0, 2, 0], [0, 0, 5, 0], [0, 0, 6, 0], [0, 0, 8, 0], [0, 0, 9, 0], [0, 0, 10, 0], [0, 0, 11, 0], [0, 0, 13, 0], [0, 1, 2, 0], [0, 1, 5, 0], [0, 1, 6, 0], [0, 1, 8, 0], [0, 1, 9, 0], [0, 1, 10, 0], [0, 1, 11, 0], [0, 1, 13, 0], [0, 2, 5, 0], [0, 2, 6, 0], [0, 2, 8, 0], [0, 2, 9, 0], [0, 2, 10, 0], [0, 2, 11, 0], [0, 2, 12, 0], [0, 2, 13, 0], [0, 2, 14, 0], [0, 3, 2, 0], [0, 3, 5, 0], [0, 3, 6, 0], [0, 3, 8, 0], [0, 3, 10, 0], [0, 3, 11, 0], [0, 3, 12, 0], [0, 3, 13, 0], [0, 6, 2, 0], [0, 6, 6, 0], [0, 6, 8, 0], [0, 6, 10, 0], [0, 6, 11, 0], [0, 6, 14, 0], [0, 7, 1, 0], [0, 7, 2, 0], [0, 7, 5, 0], [0, 7, 6, 0], [0, 7, 8, 0], [0, 7, 9, 0], [0, 7, 10, 0], [0, 7, 11, 0], [0, 7, 12, 0], [0, 7, 13, 0], [0, 11, 1, 0], [0, 11, 2, 0], [0, 11, 5, 0], [0, 11, 6, 0], [0, 11, 8, 0], [0, 11, 9, 0], [0, 11, 10, 0], [0, 11, 11, 0], [0, 11, 12, 0], [0, 11, 13, 0], [0, 11, 14, 0], [0, 12, 1, 0], [0, 12, 2, 0], [0, 12, 5, 0], [0, 12, 8, 0], [0, 12, 9, 0], [0, 12, 10, 0], [0, 12, 11, 0], [0, 12, 12, 0], [0, 12, 13, 0], [0, 13, 1, 0], [0, 13, 2, 0], [0, 13, 5, 0], [0, 13, 6, 0], [0, 13, 8, 0], [0, 13, 9, 0], [0, 13, 10, 0], [0, 13, 11, 0], [0, 13, 12, 0], [0, 13, 13, 0], [0, 13, 14, 0], [0, 14, 1, 0], [0, 14, 2, 0], [0, 14, 5, 0], [0, 14, 6, 0], [0, 14, 8, 0], [0, 14, 9, 0], [0, 14, 10, 0], [0, 14, 11, 0], [0, 14, 12, 0], [0, 14, 13, 0], [0, 14, 14, 0], [0, 17, 1, 0], [0, 17, 2, 0], [0, 17, 5, 0], [0, 17, 6, 0], [0, 17, 8, 0], [0, 17, 9, 0], [0, 17, 10, 0], [0, 17, 11, 0], [0, 17, 12, 0], [0, 17, 13, 0], [0, 17, 14, 0], [0, 18, 1, 0], [0, 18, 2, 0], [0, 18, 5, 0], [0, 18, 6, 0], [0, 18, 8, 0], [0, 18, 9, 0], [0, 18, 10, 0], [0, 18, 11, 0], [0, 18, 12, 0], [0, 18, 13, 0], [0, 18, 14, 0], [0, 19, 5, 0], [0, 19, 6, 0], [0, 19, 8, 0], [0, 19, 9, 0], [0, 19, 11, 0], [0, 19, 12, 0], [0, 19, 14, 0], [0, 20, 1, 0], [0, 20, 2, 0], [0, 20, 5, 0], [0, 20, 6, 0], [0, 20, 8, 0], [0, 20, 9, 0], [0, 20, 10, 0], [0, 20, 11, 0], [0, 20, 12, 0], [0, 20, 13, 0], [0, 20, 14, 0], [0, 23, 1, 0], [0, 23, 2, 0], [0, 23, 5, 0], [0, 23, 6, 0], [0, 23, 8, 0], [0, 23, 9, 0], [0, 23, 10, 0], [0, 23, 11, 0], [0, 23, 12, 0], [0, 23, 13, 0], [0, 23, 14, 0], [0, 24, 1, 0], [0, 24, 2, 0], [0, 24, 5, 0], [0, 24, 6, 0], [0, 24, 8, 0], [0, 24, 9, 0], [0, 24, 10, 0], [0, 24, 11, 0], [0, 24, 12, 0], [0, 24, 13, 0], [0, 24, 14, 0], [0, 25, 2, 0], [0, 25, 5, 0], [0, 25, 6, 0], [0, 25, 8, 0], [0, 25, 9, 0], [0, 25, 10, 0], [0, 25, 11, 0], [0, 25, 12, 0], [0, 25, 14, 0], [0, 26, 2, 0], [0, 26, 5, 0], [0, 26, 6, 0], [0, 26, 8, 0], [0, 26, 11, 0], [0, 26, 13, 0], [0, 27, 5, 0], [0, 27, 9, 0], [0, 27, 10, 0], [0, 27, 11, 0], [0, 27, 13, 0], [0, 27, 14, 0], [0, 28, 1, 0], [0, 28, 2, 0], [0, 28, 5, 0], [0, 28, 6, 0], [0, 28, 8, 0], [0, 28, 9, 0], [0, 28, 11, 0], [0, 28, 12, 0], [0, 28, 13, 0], [0, 28, 14, 0], [0, 29, 2, 0], [0, 29, 5, 0], [0, 29, 6, 0], [0, 29, 8, 0], [0, 29, 11, 0], [0, 29, 13, 0], [0, 30, 2, 0], [0, 30, 5, 0], [0, 30, 6, 0], [0, 30, 8, 0], [0, 30, 9, 0], [0, 30, 10, 0], [0, 30, 11, 0], [0, 30, 12, 0], [0, 30, 13, 0], [0, 31, 1, 0], [0, 31, 2, 0], [0, 31, 5, 0], [0, 31, 6, 0], [0, 31, 8, 0], [0, 31, 9, 0], [0, 31, 11, 0], [0, 31, 12, 0], [0, 31, 13, 0], [0, 31, 14, 0], [0, 32, 2, 0], [0, 32, 5, 0], [0, 32, 6, 0], [0, 32, 8, 0], [0, 32, 9, 0], [0, 32, 10, 0], [0, 32, 11, 0], [0, 32, 12, 0], [0, 32, 13, 0], [0, 33, 5, 0], [0, 33, 8, 0], [0, 33, 9, 0], [0, 33, 10, 0], [0, 33, 11, 0], [0, 33, 12, 0], [0, 33, 13, 0], [0, 34, 1, 0], [0, 34, 2, 0], [0, 34, 5, 0], [0, 34, 6, 0], [0, 34, 8, 0], [0, 34, 9, 0], [0, 34, 10, 0], [0, 34, 11, 0], [0, 34, 12, 0], [0, 34, 13, 0], [0, 35, 1, 0], [0, 35, 2, 0], [0, 35, 5, 0], [0, 35, 6, 0], [0, 35, 8, 0], [0, 35, 9, 0], [0, 35, 10, 0], [0, 35, 11, 0], [0, 35, 12, 0], [0, 35, 13, 0], [0, 35, 14, 0], [0, 36, 2, 0], [0, 36, 5, 0], [0, 36, 6, 0], [0, 36, 8, 0], [0, 36, 9, 0], [0, 36, 10, 0], [0, 36, 11, 0], [0, 36, 12, 0], [0, 36, 13, 0], [0, 37, 5, 0], [0, 37, 8, 0], [0, 37, 9, 0], [0, 37, 10, 0], [0, 37, 11, 0], [0, 37, 13, 0], [0, 37, 14, 0], [0, 38, 2, 0], [0, 38, 5, 0], [0, 38, 6, 0], [0, 38, 8, 0], [0, 38, 9, 0], [0, 38, 10, 0], [0, 38, 11, 0], [0, 38, 12, 0], [0, 38, 13, 0], [0, 38, 14, 0], [0, 39, 1, 0], [0, 39, 2, 0], [0, 39, 5, 0], [0, 39, 6, 0], [0, 39, 8, 0], [0, 39, 9, 0], [0, 39, 10, 0], [0, 39, 11, 0], [0, 39, 12, 0], [0, 39, 13, 0], [0, 39, 14, 0], [1, 7, 5, 1], [1, 12, 2, 1], [1, 12, 11, 1], [1, 23, 8, 1], [1, 24, 2, 1], [1, 24, 11, 1], [1, 25, 5, 1], [1, 25, 14, 1], [1, 26, 8, 1], [1, 28, 5, 1], [1, 28, 14, 1], [1, 29, 8, 1], [1, 31, 5, 1], [1, 31, 14, 1], [1, 32, 8, 1], [1, 35, 8, 1], [1, 39, 2, 1], [1, 39, 11, 1], [1, 0, 5, 2], [1, 1, 8, 2], [1, 3, 5, 2], [1, 6, 14, 2], [1, 7, 8, 2], [1, 11, 2, 2], [1, 11, 11, 2], [1, 12, 5, 2], [1, 13, 8, 2], [1, 14, 2, 2], [1, 14, 11, 2], [1, 17, 2, 2], [1, 17, 11, 2], [1, 18, 5, 2], [1, 18, 14, 2], [1, 19, 8, 2], [1, 20, 2, 2], [1, 20, 11, 2], [1, 23, 2, 2], [1, 23, 11, 2], [1, 24, 5, 2], [1, 24, 14, 2], [1, 25, 8, 2], [1, 26, 2, 2], [1, 26, 11, 2], [1, 27, 5, 2], [1, 27, 14, 2], [1, 28, 8, 2], [1, 29, 2, 2], [1, 29, 11, 2], [1, 30, 5, 2], [1, 31, 8, 2], [1, 32, 2, 2], [1, 32, 11, 2], [1, 33, 5, 2], [1, 34, 8, 2], [1, 35, 2, 2], [1, 35, 11, 2], [1, 37, 8, 2], [1, 38, 2, 2], [1, 38, 11, 2], [1, 39, 5, 2], [1, 39, 14, 2], [1, 0, 8, 3], [1, 1, 2, 3], [1, 1, 11, 3], [1, 3, 8, 3], [1, 6, 8, 3], [1, 7, 2, 3], [1, 7, 11, 3], [1, 12, 8, 3], [1, 13, 2, 3], [1, 13, 11, 3], [1, 14, 5, 3], [1, 14, 14, 3], [1, 17, 5, 3], [1, 17, 14, 3], [1, 18, 8, 3], [1, 19, 11, 3], [1, 20, 5, 3], [1, 20, 14, 3], [1, 23, 5, 3], [1, 23, 14, 3], [1, 24, 8, 3], [1, 25, 2, 3], [1, 25, 11, 3], [1, 26, 5, 3], [1, 28, 2, 3], [1, 28, 11, 3], [1, 29, 5, 3], [1, 30, 8, 3], [1, 31, 2, 3], [1, 31, 11, 3], [1, 32, 5, 3], [1, 33, 8, 3], [1, 34, 2, 3], [1, 34, 11, 3], [1, 35, 5, 3], [1, 35, 14, 3], [1, 37, 11, 3], [1, 38, 5, 3], [1, 38, 14, 3], [1, 39, 8, 3], [1, 1, 8, 5], [1, 3, 5, 5], [1, 6, 14, 5], [1, 7, 8, 5], [1, 11, 2, 5], [1, 11, 11, 5], [1, 12, 5, 5], [1, 13, 8, 5], [1, 14, 2, 5], [1, 14, 11, 5], [1, 17, 2, 5], [1, 17, 11, 5], [1, 18, 5, 5], [1, 18, 14, 5], [1, 19, 8, 5], [1, 20, 2, 5], [1, 20, 11, 5], [1, 23, 2, 5], [1, 23, 11, 5], [1, 24, 5, 5], [1, 24, 14, 5], [1, 25, 8, 5], [1, 26, 2, 5], [1, 26, 11, 5], [1, 27, 5, 5], [1, 27, 14, 5], [1, 28, 8, 5], [1, 29, 2, 5], [1, 29, 11, 5], [1, 30, 5, 5], [1, 31, 8, 5], [1, 32, 2, 5], [1, 32, 11, 5], [1, 33, 5, 5], [1, 34, 8, 5], [1, 35, 2, 5], [1, 35, 11, 5], [1, 37, 8, 5], [1, 38, 2, 5], [1, 38, 11, 5], [1, 39, 5, 5], [1, 39, 14, 5], [1, 1, 2, 6], [1, 1, 11, 6], [1, 3, 8, 6], [1, 7, 2, 6], [1, 7, 11, 6], [1, 11, 5, 6], [1, 11, 14, 6], [1, 12, 8, 6], [1, 13, 2, 6], [1, 13, 11, 6], [1, 14, 5, 6], [1, 14, 14, 6], [1, 17, 5, 6], [1, 17, 14, 6], [1, 19, 11, 6], [1, 23, 5, 6], [1, 23, 14, 6], [1, 24, 8, 6], [1, 25, 2, 6], [1, 25, 11, 6], [1, 26, 5, 6], [1, 28, 2, 6], [1, 28, 11, 6], [1, 29, 5, 6], [1, 30, 8, 6], [1, 31, 2, 6], [1, 31, 11, 6], [1, 32, 5, 6], [1, 35, 5, 6], [1, 35, 14, 6], [1, 39, 8, 6], [1, 1, 5, 7], [1, 3, 2, 7], [1, 3, 11, 7], [1, 7, 5, 7], [1, 12, 2, 7], [1, 12, 11, 7], [1, 18, 2, 7], [1, 18, 11, 7], [1, 19, 5, 7], [1, 19, 14, 7], [1, 23, 8, 7], [1, 24, 2, 7], [1, 24, 11, 7], [1, 25, 5, 7], [1, 25, 14, 7], [1, 26, 8, 7], [1, 28, 5, 7], [1, 28, 14, 7], [1, 29, 8, 7], [1, 30, 2, 7], [1, 30, 11, 7], [1, 32, 8, 7], [1, 35, 8, 7], [1, 37, 5, 7], [1, 37, 14, 7], [1, 39, 2, 7], [1, 39, 11, 7]]
    static let comma: [[Int]] = [[2, 2, 5, 2], [2, 2, 8, 5], [2, 2, 14, 5], [2, 2, 11, 6], [2, 2, 2, 7], [2, 2, 8, 7], [2, 2, 14, 7], [2, 3, 2, 3], [2, 3, 2, 5], [2, 3, 14, 5], [2, 3, 5, 6], [2, 3, 8, 7], [2, 6, 2, 3], [2, 6, 8, 5], [2, 6, 2, 7], [2, 6, 8, 7], [2, 6, 14, 7], [2, 7, 11, 2], [2, 7, 2, 3], [2, 7, 8, 3], [2, 7, 14, 5], [2, 7, 8, 7], [2, 10, 2, 3], [2, 10, 8, 3], [2, 10, 2, 5], [2, 10, 14, 5], [2, 10, 11, 6], [2, 10, 2, 7], [2, 10, 8, 7], [2, 10, 14, 7], [2, 11, 11, 2], [2, 11, 5, 6], [2, 11, 2, 7], [2, 11, 14, 7], [2, 12, 11, 2], [2, 12, 2, 5], [2, 12, 8, 5], [2, 12, 14, 5], [2, 12, 2, 7], [2, 12, 8, 7], [2, 13, 5, 2], [2, 13, 2, 3], [2, 13, 8, 3], [2, 13, 2, 5], [2, 13, 14, 5], [2, 13, 5, 6], [2, 13, 11, 6], [2, 13, 14, 7], [2, 14, 5, 2], [2, 14, 11, 2], [2, 14, 2, 3], [2, 14, 8, 5], [2, 14, 14, 5], [2, 14, 11, 6], [2, 17, 2, 5], [2, 17, 5, 6], [2, 17, 11, 6], [2, 17, 8, 7], [2, 18, 11, 2], [2, 18, 8, 3], [2, 18, 2, 5], [2, 18, 8, 5], [2, 18, 5, 6], [2, 18, 11, 6], [2, 18, 2, 7], [2, 18, 8, 7], [2, 20, 11, 2], [2, 20, 8, 3], [2, 20, 2, 5], [2, 20, 14, 5], [2, 20, 11, 6], [2, 23, 11, 2], [2, 23, 2, 3], [2, 23, 8, 3], [2, 23, 2, 5], [2, 23, 5, 6], [2, 23, 8, 7], [2, 23, 14, 7], [2, 24, 11, 2], [2, 24, 14, 5], [2, 24, 5, 6], [2, 24, 11, 6], [2, 24, 2, 7], [2, 25, 5, 2], [2, 25, 11, 2], [2, 25, 2, 3], [2, 25, 8, 3], [2, 25, 8, 5], [2, 25, 2, 7], [2, 25, 8, 7], [2, 25, 14, 7], [2, 26, 11, 2], [2, 26, 8, 3], [2, 26, 2, 5], [2, 26, 14, 5], [2, 26, 5, 6], [2, 26, 2, 7], [2, 26, 14, 7], [2, 27, 11, 2], [2, 27, 2, 5], [2, 27, 8, 5], [2, 27, 14, 5], [2, 27, 5, 6], [2, 27, 11, 6], [2, 27, 8, 7], [2, 28, 11, 2], [2, 28, 2, 5], [2, 28, 8, 5], [2, 28, 2, 7], [2, 28, 8, 7], [2, 31, 5, 2], [2, 31, 11, 2], [2, 31, 8, 5], [2, 31, 2, 7], [2, 31, 8, 7], [2, 31, 14, 7], [2, 32, 2, 3], [2, 32, 8, 3], [2, 32, 8, 5], [2, 32, 14, 5], [2, 32, 5, 6], [2, 32, 11, 6], [2, 33, 5, 2], [2, 33, 11, 2], [2, 33, 8, 5], [2, 33, 2, 7], [2, 33, 14, 7], [2, 34, 5, 2], [2, 34, 2, 3], [2, 34, 8, 7], [2, 36, 5, 2], [2, 36, 2, 3], [2, 36, 8, 3], [2, 36, 5, 6], [2, 36, 2, 7], [2, 36, 8, 7], [2, 37, 5, 2], [2, 37, 11, 2], [2, 37, 2, 5], [2, 37, 2, 7], [2, 37, 8, 7], [2, 38, 5, 2], [2, 38, 11, 2], [2, 38, 8, 5], [2, 38, 14, 5], [2, 38, 8, 7], [2, 39, 2, 3], [2, 39, 8, 3], [2, 39, 14, 5], [2, 39, 2, 7]]
    static let closeErrors: [[Int]] = [[0, 32, 9, 0, 7, 117], [0, 38, 6, 0, 7, 105], [0, 26, 11, 0, 6, 111], [0, 31, 12, 0, 9, 111], [0, 14, 2, 0, 10, 111], [0, 36, 10, 0, 7, 105], [0, 0, 13, 0, 5, 111], [0, 33, 13, 0, 8, 111], [0, 11, 6, 0, 8, 105], [0, 28, 5, 0, 4, 105], [0, 12, 5, 0, 12, 117], [0, 32, 12, 0, 7, 111], [0, 7, 10, 0, 1, 105], [0, 2, 9, 0, 3, 105], [0, 11, 13, 0, 15, 111], [0, 25, 2, 0, 1, 105], [0, 26, 5, 0, 8, 105], [0, 36, 13, 0, 3, 105], [0, 33, 10, 0, 3, 111], [0, 19, 12, 0, 7, 105], [0, 6, 11, 0, 9, 105], [0, 28, 2, 0, 9, 111], [0, 6, 2, 0, 10, 111], [0, 7, 12, 0, 8, 111], [0, 35, 9, 0, 12, 117], [0, 36, 2, 0, 2, 105], [0, 20, 2, 0, 8, 105], [0, 39, 8, 0, 3, 117], [0, 36, 13, 0, 5, 111], [0, 34, 9, 0, 6, 105], [0, 6, 2, 0, 10, 117], [0, 29, 2, 0, 13, 117], [0, 14, 12, 0, 12, 111], [0, 29, 13, 0, 15, 117], [0, 28, 9, 0, 10, 105], [0, 11, 11, 0, 4, 111], [0, 31, 12, 0, 12, 117], [0, 13, 12, 0, 11, 117], [0, 2, 9, 0, 9, 105], [0, 11, 12, 0, 4, 117], [0, 30, 11, 0, 5, 111], [0, 26, 11, 0, 10, 105], [0, 31, 6, 0, 2, 105], [0, 12, 9, 0, 1, 105], [0, 25, 12, 0, 9, 111], [0, 7, 1, 0, 1, 105], [0, 1, 9, 0, 11, 105], [0, 25, 12, 0, 9, 117], [0, 32, 13, 0, 1, 105], [0, 11, 9, 0, 14, 105], [0, 3, 10, 0, 2, 105], [0, 32, 9, 0, 7, 111], [0, 20, 6, 0, 4, 111], [0, 24, 14, 0, 5, 105], [0, 35, 6, 0, 3, 105], [0, 13, 1, 0, 2, 117], [0, 7, 6, 0, 1, 105], [0, 12, 10, 0, 1, 105], [0, 20, 5, 0, 11, 117], [0, 11, 12, 0, 15, 117], [0, 12, 12, 0, 7, 105], [0, 11, 10, 0, 14, 105], [0, 35, 2, 0, 1, 105], [0, 31, 11, 0, 2, 105], [0, 32, 12, 0, 11, 111], [0, 36, 10, 0, 3, 105], [0, 7, 8, 0, 1, 105], [0, 17, 8, 0, 5, 105], [0, 32, 12, 0, 5, 105], [0, 39, 2, 0, 7, 105], [0, 39, 9, 0, 7, 105], [0, 38, 10, 0, 1, 105], [0, 29, 6, 0, 3, 105], [0, 11, 5, 0, 13, 117], [0, 23, 10, 0, 10, 105], [0, 39, 13, 0, 7, 105], [0, 7, 2, 0, 9, 117], [0, 31, 5, 0, 10, 111], [0, 19, 6, 0, 7, 105], [0, 37, 10, 0, 11, 105], [0, 0, 9, 0, 9, 105], [0, 34, 11, 0, 2, 111], [0, 13, 10, 0, 4, 105], [0, 12, 5, 0, 1, 105], [0, 28, 11, 0, 4, 105], [0, 3, 13, 0, 4, 117], [0, 2, 10, 0, 11, 105], [0, 36, 11, 0, 3, 105], [0, 34, 2, 0, 2, 111], [0, 39, 5, 0, 10, 111], [0, 17, 2, 0, 5, 105], [0, 39, 6, 0, 7, 105], [0, 30, 12, 0, 9, 111], [0, 30, 12, 0, 5, 111], [0, 31, 2, 0, 10, 117], [0, 39, 13, 0, 3, 111], [0, 30, 6, 0, 3, 105], [0, 34, 12, 0, 8, 117], [0, 13, 12, 0, 2, 111], [0, 29, 2, 0, 10, 105], [0, 25, 2, 0, 10, 111], [0, 35, 12, 0, 12, 111], [0, 27, 9, 0, 8, 105], [0, 34, 6, 0, 2, 111], [0, 38, 2, 0, 1, 105], [0, 11, 12, 0, 10, 105], [0, 14, 6, 0, 7, 105], [0, 32, 6, 0, 7, 117], [0, 23, 6, 0, 6, 105], [0, 6, 6, 0, 1, 105], [0, 7, 10, 0, 4, 105], [0, 26, 6, 0, 6, 117], [0, 3, 5, 0, 4, 117], [0, 1, 11, 0, 5, 117], [0, 13, 6, 0, 4, 105], [0, 23, 2, 0, 8, 105], [0, 0, 5, 0, 5, 111], [0, 25, 5, 0, 3, 111], [0, 12, 12, 0, 14, 117], [0, 34, 8, 0, 2, 117], [0, 36, 6, 0, 2, 105], [0, 28, 2, 0, 8, 105], [0, 27, 11, 0, 8, 105], [0, 20, 12, 0, 8, 105], [0, 7, 6, 0, 6, 105], [0, 35, 10, 0, 3, 105], [0, 30, 13, 0, 1, 105], [0, 11, 11, 0, 4, 117], [0, 37, 13, 0, 7, 105], [0, 39, 11, 0, 0, 105], [0, 29, 13, 0, 15, 111], [0, 25, 2, 0, 3, 111], [0, 20, 12, 0, 4, 111], [0, 7, 2, 0, 2, 105], [0, 2, 9, 0, 12, 117], [0, 11, 6, 0, 4, 111], [0, 13, 13, 0, 11, 111], [0, 39, 5, 0, 10, 117], [0, 35, 13, 0, 3, 105], [0, 6, 2, 0, 4, 105], [0, 26, 6, 0, 8, 105], [0, 3, 13, 0, 2, 105], [0, 13, 12, 0, 8, 117], [0, 25, 14, 0, 7, 105], [0, 29, 13, 0, 8, 117], [0, 36, 13, 0, 5, 117], [0, 0, 5, 0, 10, 111], [0, 30, 2, 0, 7, 105], [0, 0, 6, 0, 5, 111], [0, 32, 12, 0, 11, 117], [0, 31, 13, 0, 2, 105], [0, 7, 9, 0, 11, 117], [0, 20, 13, 0, 8, 105], [0, 19, 5, 0, 10, 117], [0, 34, 9, 0, 2, 117], [0, 29, 5, 0, 10, 105], [0, 29, 11, 0, 8, 117], [0, 3, 2, 0, 2, 105], [0, 28, 5, 0, 9, 111], [0, 7, 9, 0, 8, 105], [0, 39, 13, 0, 12, 111], [0, 36, 5, 0, 5, 111], [0, 20, 2, 0, 4, 111], [0, 34, 11, 0, 6, 105], [0, 30, 9, 0, 11, 105], [0, 36, 6, 0, 3, 105], [0, 13, 13, 0, 2, 117], [0, 26, 8, 0, 6, 111], [0, 29, 8, 0, 10, 105], [0, 39, 9, 0, 3, 117], [0, 28, 5, 0, 6, 105], [0, 31, 11, 0, 9, 105], [0, 20, 10, 0, 8, 105], [0, 31, 2, 0, 7, 105], [0, 11, 12, 0, 12, 111], [0, 13, 1, 0, 6, 105], [0, 0, 10, 0, 11, 105], [0, 24, 5, 0, 8, 117], [0, 30, 12, 0, 3, 105], [0, 31, 13, 0, 7, 105], [0, 6, 2, 0, 5, 105], [0, 30, 5, 0, 5, 111], [0, 37, 5, 0, 7, 105], [0, 32, 13, 0, 9, 105], [0, 23, 1, 0, 0, 105], [0, 30, 11, 0, 7, 105], [0, 38, 11, 0, 9, 105], [0, 33, 10, 0, 1, 105], [0, 7, 6, 0, 4, 105], [0, 17, 9, 0, 5, 105], [0, 7, 5, 0, 8, 105], [0, 38, 10, 0, 7, 105], [0, 33, 12, 0, 15, 117], [0, 35, 9, 0, 9, 105], [0, 23, 9, 0, 6, 105], [0, 17, 12, 0, 10, 111], [0, 3, 12, 0, 11, 117], [0, 35, 13, 0, 12, 111], [0, 0, 2, 0, 7, 105], [0, 32, 2, 0, 9, 105]]
    static let commaErrors: [[Int]] = [[0, 3, 6, 0, 3, 12289], [0, 17, 10, 0, 6, 12289], [0, 11, 6, 0, 7, 12289], [0, 30, 6, 0, 4, 12289], [0, 3, 12, 0, 3, 12289], [0, 23, 2, 0, 3, 12289], [0, 0, 5, 0, 4, 12289], [0, 35, 1, 0, 4, 12289], [0, 2, 9, 0, 2, 12289], [0, 30, 5, 0, 4, 12289], [0, 27, 13, 0, 3, 12289], [0, 23, 13, 0, 3, 12289], [0, 27, 5, 0, 2, 12289], [0, 11, 9, 0, 7, 12289], [0, 36, 10, 0, 8, 12289], [0, 35, 8, 0, 4, 12289], [0, 23, 10, 0, 7, 12289], [0, 0, 10, 0, 4, 12289], [0, 19, 5, 0, 2, 12289], [0, 20, 10, 0, 9, 12289], [0, 39, 12, 0, 8, 12289], [0, 32, 12, 0, 10, 12289], [0, 19, 8, 0, 13, 12289], [0, 6, 10, 0, 8, 12289], [0, 11, 1, 0, 7, 12289], [0, 25, 10, 0, 2, 12289], [0, 23, 8, 0, 3, 12289], [0, 35, 8, 0, 13, 12289], [0, 38, 8, 0, 13, 12289], [0, 12, 12, 0, 10, 12289], [0, 14, 10, 0, 8, 12289], [0, 23, 5, 0, 3, 12289], [0, 3, 5, 0, 3, 12289], [0, 1, 8, 0, 13, 12289], [0, 30, 2, 0, 4, 12289], [0, 31, 12, 0, 8, 12289], [0, 3, 11, 0, 3, 12289], [0, 20, 8, 0, 14, 12289], [0, 11, 13, 0, 7, 12289], [0, 27, 10, 0, 9, 12289], [0, 37, 10, 0, 8, 12289], [0, 23, 12, 0, 7, 12289], [0, 19, 12, 0, 2, 12289], [0, 25, 5, 0, 2, 12289], [0, 12, 10, 0, 6, 12289], [0, 2, 11, 0, 2, 12289], [0, 35, 9, 0, 4, 12289], [0, 35, 10, 0, 4, 12289], [0, 38, 10, 0, 8, 12289], [0, 3, 8, 0, 3, 12289], [0, 11, 10, 0, 11, 12289], [0, 13, 8, 0, 12, 12289], [0, 30, 11, 0, 4, 12289], [0, 23, 10, 0, 3, 12289], [0, 30, 10, 0, 8, 12289], [0, 2, 10, 0, 8, 12289], [0, 7, 12, 0, 7, 12289], [0, 25, 2, 0, 2, 12289], [0, 14, 8, 0, 13, 12289], [0, 28, 8, 0, 12, 12289], [0, 3, 12, 0, 7, 12289], [0, 2, 8, 0, 2, 12289], [0, 1, 13, 0, 4, 12289], [0, 39, 8, 0, 13, 12289], [0, 23, 8, 0, 12, 12289], [0, 11, 8, 0, 7, 12289], [0, 25, 6, 0, 2, 12289], [0, 34, 12, 0, 7, 12289], [0, 36, 8, 0, 13, 12289], [0, 30, 8, 0, 4, 12289], [0, 17, 12, 0, 6, 12289], [0, 34, 10, 0, 7, 12289], [0, 2, 8, 0, 13, 12289], [0, 1, 6, 0, 4, 12289], [0, 34, 8, 0, 12, 12289], [0, 24, 10, 0, 6, 12289], [0, 11, 11, 0, 7, 12289], [0, 0, 8, 0, 13, 12289], [0, 2, 5, 0, 2, 12289], [0, 38, 12, 0, 8, 12289], [0, 7, 8, 0, 12, 12289], [0, 0, 11, 0, 4, 12289], [0, 30, 8, 0, 13, 12289], [0, 19, 9, 0, 2, 12289], [0, 1, 2, 0, 4, 12289], [0, 25, 8, 0, 2, 12289], [0, 24, 12, 0, 6, 12289], [0, 3, 10, 0, 3, 12289], [0, 35, 2, 0, 4, 12289], [0, 24, 8, 0, 11, 12289], [0, 35, 6, 0, 4, 12289], [0, 18, 12, 0, 6, 12289], [0, 25, 12, 0, 2, 12289], [0, 1, 11, 0, 4, 12289], [0, 35, 10, 0, 8, 12289], [0, 36, 12, 0, 8, 12289], [0, 1, 5, 0, 4, 12289], [0, 23, 1, 0, 3, 12289], [0, 25, 11, 0, 2, 12289], [0, 2, 6, 0, 2, 12289], [0, 25, 10, 0, 8, 12289], [0, 1, 10, 0, 8, 12289], [0, 17, 8, 0, 11, 12289], [0, 19, 8, 0, 2, 12289], [0, 7, 10, 0, 7, 12289], [0, 12, 11, 0, 6, 12289], [0, 27, 13, 0, 2, 12289], [0, 2, 12, 0, 8, 12289], [0, 12, 8, 0, 15, 12289], [0, 25, 12, 0, 8, 12289], [0, 11, 2, 0, 7, 12289], [0, 28, 12, 0, 7, 12289], [0, 0, 10, 0, 8, 12289], [0, 33, 8, 0, 16, 12289], [0, 12, 9, 0, 6, 12289], [0, 35, 12, 0, 4, 12289], [0, 14, 12, 0, 8, 12289], [0, 0, 6, 0, 4, 12289], [0, 1, 10, 0, 4, 12289], [0, 35, 5, 0, 4, 12289], [0, 32, 8, 0, 15, 12289], [0, 27, 9, 0, 2, 12289], [0, 0, 13, 0, 4, 12289], [0, 27, 9, 0, 3, 12289], [0, 2, 10, 0, 2, 12289], [0, 19, 12, 0, 8, 12289], [0, 30, 12, 0, 4, 12289], [0, 25, 8, 0, 13, 12289], [0, 33, 12, 0, 11, 12289], [0, 27, 10, 0, 2, 12289], [0, 6, 8, 0, 13, 12289], [0, 30, 12, 0, 8, 12289], [0, 1, 8, 0, 4, 12289], [0, 0, 8, 0, 4, 12289], [0, 3, 2, 0, 3, 12289], [0, 19, 11, 0, 2, 12289], [0, 13, 10, 0, 7, 12289], [0, 3, 13, 0, 3, 12289], [0, 12, 8, 0, 6, 12289], [0, 2, 13, 0, 2, 12289], [0, 39, 10, 0, 8, 12289], [0, 18, 10, 0, 6, 12289], [0, 13, 12, 0, 7, 12289], [0, 35, 11, 0, 4, 12289], [0, 11, 12, 0, 7, 12289], [0, 23, 11, 0, 3, 12289], [0, 30, 13, 0, 4, 12289], [0, 12, 1, 0, 6, 12289], [0, 12, 12, 0, 6, 12289], [0, 27, 11, 0, 2, 12289]]

    static func keys(_ d: [Int]) -> String {
        switch d[0] {
        case 0: return nouns[d[1]] + "wo" + verbs[d[2]]
        case 1: return places[d[3]] + "de" + nouns[d[1]] + "wo" + verbs[d[2]]
        default: return nouns[d[1]] + "ha、" + places[d[3]] + "de" + verbs[d[2]]
        }
    }

    static func replaced(_ d: [Int]) -> (typed: String, original: String, position: Int, intended: Character) {
        var chars = Array(keys(d))
        let intended = chars[d[4]]
        chars[d[4]] = Character(Unicode.Scalar(UInt32(d[5]))!)
        return (String(chars), keys(d), d[4], intended)
    }

    private func setup() -> (convert: (String) -> Candidate?, model: HaniWordSpatialModel) {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_rate", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true, learningType: .nothing,
            maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: .empty, specialCandidateProviders: [],
            typoCorrectionMode: .disabled, metadata: .init(versionString: "HaniWord tests")
        )
        return ({ keys in
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }, HaniWordSpatialModel.standard(landscape: false))
    }

    /// 替えた列ごとの点 (choose と同じ確かめ)
    private func scored(_ original: String, _ alternatives: [HaniWordTypoAlternative], _ convert: (String) -> Candidate?) -> [(alternative: HaniWordTypoAlternative, gain: Double)] {
        guard let base = convert(original) else {
            return []
        }
        return alternatives.compactMap { a in
            guard let c = convert(a.typed), c.text != base.text,
                  HaniWordCandidates.reading(of: c) == HaniWordCandidates.katakana(HaniWordTypo.romanReading(a.typed)),
                  !c.text.contains(where: { $0.isASCII && $0.isLetter }) else {
                return nil
            }
            return (a, Double(c.value) - Double(base.value) + a.spatial + a.timing)
        }
    }

    private static let lines = [6.0, 8.0, 10.0, 12.0, 14.0]

    private func touches(_ typed: String, at position: Int?, toward: Character?) -> [HaniWordTouchPoint?] {
        var result: [HaniWordTouchPoint?] = Array(typed).map { _ in HaniWordTouchPoint.zero }
        if let position, let toward, let o = HaniWordKeyLayout.offset(from: Array(typed)[position], to: toward) {
            let length = (o.dx * o.dx + o.dy * o.dy).squareRoot()
            result[position] = HaniWordTouchPoint(dx: o.dx / length * 0.45, dy: o.dy / length * 0.45)
        }
        return result
    }

    func testCloseKeyRate() throws {
        try XCTSkipUnless(Self.enabled)
        let (convert, model) = self.setup()
        let isClose = { (a: HaniWordTypoAlternative) in a.kind == .substitution && "aiueo".contains(a.from) && "aiueo".contains(a.to) }
        var best: [(gain: Double, close: Bool)] = []
        for d in Self.correct {
            let typed = Self.keys(d)
            let s = self.scored(typed, HaniWordTypo.alternatives(typed: typed, touches: self.touches(typed, at: nil, toward: nil), model: model, insertion: true), convert)
            if let top = s.max(by: { $0.gain < $1.gain }) {
                best.append((top.gain, isClose(top.alternative)))
            }
        }
        var errors: [(fix: Double?, other: Double?)] = []
        for d in Self.closeErrors {
            let e = Self.replaced(d)
            let s = self.scored(e.typed, HaniWordTypo.alternatives(typed: e.typed, touches: self.touches(e.typed, at: e.position, toward: e.intended), model: model, insertion: true), convert)
            errors.append((s.first { $0.alternative.typed == e.original }?.gain, s.filter { $0.alternative.typed != e.original }.map(\.gain).max()))
        }
        for line in Self.lines {
            let close = best.filter { $0.gain >= line && $0.close }.count
            let any = best.filter { $0.gain >= line }.count
            let fixed = errors.filter { ($0.fix ?? -.infinity) >= line && ($0.fix ?? -.infinity) >= ($0.other ?? -.infinity) }.count
            let wrong = errors.filter { ($0.other ?? -.infinity) >= line && ($0.other ?? -.infinity) > ($0.fix ?? -.infinity) }.count
            print("HANIWORD_TYPO_RATE close line=\(line) correct=\(Self.correct.count) close_shown=\(close) any_shown=\(any) errors=\(errors.count) fixed=\(fixed) wrong=\(wrong)")
        }
    }

    func testCommaKeyRate() throws {
        try XCTSkipUnless(Self.enabled)
        let (convert, model) = self.setup()
        let fromComma = { (a: HaniWordTypoAlternative) in a.from == "、" }
        var best: [(gain: Double, comma: Bool)] = []
        var commaBest: [Double] = []
        for d in Self.comma {
            let typed = Self.keys(d)
            let s = self.scored(typed, HaniWordTypo.alternatives(typed: typed, touches: self.touches(typed, at: nil, toward: nil), model: model, insertion: true, punctuation: true), convert)
            if let top = s.max(by: { $0.gain < $1.gain }) {
                best.append((top.gain, fromComma(top.alternative)))
            }
            commaBest.append(s.filter { fromComma($0.alternative) }.map(\.gain).max() ?? -.infinity)
        }
        var errors: [(fix: Double?, other: Double?)] = []
        for d in Self.commaErrors {
            let e = Self.replaced(d)
            let s = self.scored(e.typed, HaniWordTypo.alternatives(typed: e.typed, touches: self.touches(e.typed, at: e.position, toward: e.intended), model: model, insertion: true, punctuation: true), convert)
            errors.append((s.first { $0.alternative.typed == e.original }?.gain, s.filter { $0.alternative.typed != e.original }.map(\.gain).max()))
        }
        for line in Self.lines {
            let shown = best.filter { $0.gain >= line && $0.comma }.count
            let any = best.filter { $0.gain >= line }.count
            let fixed = errors.filter { ($0.fix ?? -.infinity) >= line && ($0.fix ?? -.infinity) >= ($0.other ?? -.infinity) }.count
            let wrong = errors.filter { ($0.other ?? -.infinity) >= line && ($0.other ?? -.infinity) > ($0.fix ?? -.infinity) }.count
            print("HANIWORD_TYPO_RATE comma line=\(line) correct=\(Self.comma.count) comma_shown=\(shown) any_shown=\(any) errors=\(errors.count) fixed=\(fixed) wrong=\(wrong)")
        }
    }
}

/// 調べ: 英字に決まった所への 1 字足し (表に無い英字のまとまりなら足す) と、読めない所を置き換えで直した替え方の線を、別々に数える。
/// 打ち落としの組 (自作の語から読みの字を 1 つ落とした列) と、正しく打った文 (日本語だけ・英単語まじり・表に無い英字の語まじり) で数える。記録は HANIWORD_TYPO_LATIN の行 (数だけ)
final class HaniWordTypoLatinProbeTests: XCTestCase {
    /// 重いので、数えるときだけ true にする
    static let enabled = false
    /// 打った列・正しく打った列
    static let drops: [(String, String)] = [
        ("kbunnwomigaita", "kibunnwomigaita"),
        ("kibnnwomigaita", "kibunnwomigaita"),
        ("jbunngatatannda", "jibunngatatannda"),
        ("jibnngatatannda", "jibunngatatannda"),
        ("tbunnnifuita", "tabunnnifuita"),
        ("tabnnnifuita", "tabunnnifuita"),
        ("kbunnwosusuida", "kubunnwosusuida"),
        ("kubnnwosusuida", "kubunnwosusuida"),
        ("hnbunnwomigaita", "hanbunnwomigaita"),
        ("hanbnnwomigaita", "hanbunnwomigaita"),
        ("ybunngatatannda", "yobunngatatannda"),
        ("yobnngatatannda", "yobunngatatannda"),
        ("hnbunnnifuita", "honbunnnifuita"),
        ("honbnnnifuita", "honbunnnifuita"),
        ("rnbunnwosusuida", "ronbunnwosusuida"),
        ("ronbnnwosusuida", "ronbunnwosusuida"),
        ("snbunnwomigaita", "sanbunnwomigaita"),
        ("sanbnnwomigaita", "sanbunnwomigaita"),
        ("shnbunngatatannda", "shinbunngatatannda"),
        ("shinbnngatatannda", "shinbunngatatannda"),
        ("kgaminifuita", "kagaminifuita"),
        ("kagminifuita", "kagaminifuita"),
        ("kagamnifuita", "kagaminifuita"),
        ("hsamiwosusuida", "hasamiwosusuida"),
        ("hasmiwosusuida", "hasamiwosusuida"),
        ("hasamwosusuida", "hasamiwosusuida"),
        ("mkurawomigaita", "makurawomigaita"),
        ("makrawomigaita", "makurawomigaita"),
        ("makurwomigaita", "makurawomigaita"),
        ("hukigatatannda", "houkigatatannda"),
        ("houkgatatannda", "houkigatatannda"),
        ("froshikinifuita", "furoshikinifuita"),
        ("furshikinifuita", "furoshikinifuita"),
        ("furoshkinifuita", "furoshikinifuita"),
        ("furoshiknifuita", "furoshikinifuita"),
        ("tbukurowosusuida", "tebukurowosusuida"),
        ("tebkurowosusuida", "tebukurowosusuida"),
        ("tebukrowosusuida", "tebukurowosusuida"),
        ("tebukurwosusuida", "tebukurowosusuida"),
        ("sitouwomigaita", "suitouwomigaita"),
        ("suituwomigaita", "suitouwomigaita"),
        ("jurogatatannda", "jourogatatannda"),
        ("jourgatatannda", "jourogatatannda"),
        ("chritorinifuita", "chiritorinifuita"),
        ("chirtorinifuita", "chiritorinifuita"),
        ("chiritrinifuita", "chiritorinifuita"),
        ("chiritornifuita", "chiritorinifuita"),
        ("mnosashiwosusuida", "monosashiwosusuida"),
        ("monosshiwosusuida", "monosashiwosusuida"),
        ("monosashwosusuida", "monosashiwosusuida"),
        ("ennptsuwomigaita", "ennpitsuwomigaita"),
        ("ennpitswomigaita", "ennpitsuwomigaita"),
        ("kshigomugatatannda", "keshigomugatatannda"),
        ("keshgomugatatannda", "keshigomugatatannda"),
        ("keshigmugatatannda", "keshigomugatatannda"),
        ("keshigomgatatannda", "keshigomugatatannda"),
        ("fdebakonifuita", "fudebakonifuita"),
        ("fudbakonifuita", "fudebakonifuita"),
        ("fudebkonifuita", "fudebakonifuita"),
        ("fudebaknifuita", "fudebakonifuita"),
        ("sifuwosusuida", "saifuwosusuida"),
        ("saifwosusuida", "saifuwosusuida"),
        ("mganewomigaita", "meganewomigaita"),
        ("megnewomigaita", "meganewomigaita"),
        ("bushigatatannda", "boushigatatannda"),
        ("boushgatatannda", "boushigatatannda"),
        ("ktsushitanifuita", "kutsushitanifuita"),
        ("kutsshitanifuita", "kutsushitanifuita"),
        ("kutsushtanifuita", "kutsushitanifuita"),
        ("kutsushitnifuita", "kutsushitanifuita"),
        ("ksawosusuida", "kasawosusuida"),
        ("kaswosusuida", "kasawosusuida"),
        ("nabwomigaita", "nabewomigaita"),
        ("ykanngatatannda", "yakanngatatannda"),
        ("yaknngatatannda", "yakanngatatannda"),
        ("mnaitanifuita", "manaitanifuita"),
        ("manaitnifuita", "manaitanifuita"),
        ("huchouwosusuida", "houchouwosusuida"),
        ("houchuwosusuida", "houchouwosusuida"),
        ("shmojiwomigaita", "shamojiwomigaita"),
        ("shamjiwomigaita", "shamojiwomigaita"),
        ("shamojwomigaita", "shamojiwomigaita"),
        ("otmagatatannda", "otamagatatannda"),
        ("otamgatatannda", "otamagatatannda"),
        ("zrunifuita", "zarunifuita"),
        ("zarnifuita", "zarunifuita"),
        ("fkinnwosusuida", "fukinnwosusuida"),
        ("fuknnwosusuida", "fukinnwosusuida"),
        ("twashiwomigaita", "tawashiwomigaita"),
        ("tawshiwomigaita", "tawashiwomigaita"),
        ("tawashwomigaita", "tawashiwomigaita"),
        ("skkenngatatannda", "sekkenngatatannda"),
        ("sekknngatatannda", "sekkenngatatannda"),
        ("torunifuita", "taorunifuita"),
        ("taornifuita", "taorunifuita"),
        ("hburashiwosusuida", "haburashiwosusuida"),
        ("habrashiwosusuida", "haburashiwosusuida"),
        ("haburshiwosusuida", "haburashiwosusuida"),
        ("haburashwosusuida", "haburashiwosusuida"),
        ("ynomiwomigaita", "yunomiwomigaita"),
        ("yunomwomigaita", "yunomiwomigaita"),
        ("kyusugatatannda", "kyuusugatatannda"),
        ("kyuusgatatannda", "kyuusugatatannda"),
        ("dnnburinifuita", "donnburinifuita"),
        ("donnbrinifuita", "donnburinifuita"),
        ("donnburnifuita", "donnburinifuita"),
        ("sribachiwosusuida", "suribachiwosusuida"),
        ("surbachiwosusuida", "suribachiwosusuida"),
        ("suribchiwosusuida", "suribachiwosusuida"),
        ("suribachwosusuida", "suribachiwosusuida"),
        ("sirowomigaita", "seirowomigaita"),
        ("seirwomigaita", "seirowomigaita"),
        ("fsumagatatannda", "fusumagatatannda"),
        ("fusmagatatannda", "fusumagatatannda"),
        ("fusumgatatannda", "fusumagatatannda"),
        ("shujinifuita", "shoujinifuita"),
        ("shoujnifuita", "shoujinifuita"),
        ("nornnwosusuida", "norennwosusuida"),
        ("sdarewomigaita", "sudarewomigaita"),
        ("sudrewomigaita", "sudarewomigaita"),
        ("sudarwomigaita", "sudarewomigaita"),
        ("uchwagatatannda", "uchiwagatatannda"),
        ("uchiwgatatannda", "uchiwagatatannda"),
    ]
    /// 正しく打った英字まじりの文 (前の 30 は英単語の表の語、後ろの 29 は表に無い英字の語)
    static let latin: [String] = [
        "pythonnimigaita",
        "pythondemigaita",
        "excelgatatannda",
        "excelnitatannda",
        "excelwofuita",
        "slackdemigaita",
        "slackgasusuida",
        "slacknimigaita",
        "zoomnitatannda",
        "zoomwofuita",
        "zoomgatatannda",
        "githubgasusuida",
        "githubnimigaita",
        "githubdemigaita",
        "chromewofuita",
        "chromegatatannda",
        "chromenitatannda",
        "safarinimigaita",
        "safaridemigaita",
        "safarigasusuida",
        "linuxgatatannda",
        "linuxnitatannda",
        "linuxwofuita",
        "dockerdemigaita",
        "dockergasusuida",
        "dockernimigaita",
        "figmanitatannda",
        "figmawofuita",
        "figmagatatannda",
        "zorvexgasusuida",
        "zorvexnimigaita",
        "zorvexdemigaita",
        "kwendrawofuita",
        "kwendragatatannda",
        "kwendranitatannda",
        "frombelnimigaita",
        "frombeldemigaita",
        "frombelgasusuida",
        "glimtekgatatannda",
        "glimteknitatannda",
        "glimtekwofuita",
        "vorbixdemigaita",
        "vorbixgasusuida",
        "vorbixnimigaita",
        "trelnoxnitatannda",
        "trelnoxwofuita",
        "trelnoxgatatannda",
        "snarvikgasusuida",
        "snarviknimigaita",
        "snarvikdemigaita",
        "bloxterwofuita",
        "bloxtergatatannda",
        "bloxternitatannda",
        "drimpelnimigaita",
        "drimpeldemigaita",
        "drimpelgasusuida",
        "quastorgatatannda",
        "quastornitatannda",
        "quastorwofuita",
    ]

    override func setUp() async throws {
        HaniWordAutoEnglish.prepare()
        let deadline = Date().addingTimeInterval(20)
        while !HaniWordAutoEnglish.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        HaniWordAutoEnglish.forgetContext()
    }

    /// キーボードと同じ順に 1 字ずつ打つ (打った列と入力中の字)
    private func type(_ keys: String) -> (typed: String, composing: ComposingText, englishActive: Bool) {
        var english = HaniWordAutoEnglish()
        var composing = ComposingText()
        for c in keys {
            let key = String(c)
            if english.scriptInput(key, composingText: &composing, textBefore: composing.isEmpty ? "" : nil) {
                continue
            }
            english.willInput(key, inputStyle: .roman2kana, composingText: composing, textBefore: composing.isEmpty ? "" : nil)
            composing.insertAtCursorPosition(HaniWordAutoEnglish.keySymbolForm(key), inputStyle: .roman2kana)
            english.didInput(composingText: &composing)
        }
        return (english.typed, composing, english.englishActive)
    }

    private func setup() -> (String) -> Candidate? {
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_latin", isDirectory: true)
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

    /// キーボードと同じ形で「直」の候補を選ぶ (allowUnknown: 表に無い英字のまとまりにも 1 字足す、line: 読めない所を置き換えで直した替え方の線、
    /// margin: その替え方が 2 番目より margin 以上よいときだけ、protect: 表の英単語に決まった所の字を替えない)
    private func choice(_ keys: String, allowUnknown: Bool, line: Double, margin: Double? = nil, protect: Bool = false,
                        convert: (String) -> Candidate?) -> (text: String?, latin: Bool) {
        let (typed, composing, englishActive) = self.type(keys)
        let elements: [(character: Character?, directLatin: Bool)] = composing.input.map { element in
            guard case let .character(c) = element.piece else {
                return (nil, false)
            }
            return (c, element.inputStyle == .direct && c.isASCII && c.isLetter)
        }
        let latin = elements.contains { $0.directLatin }
        let insertable: [Bool]? = composing.input.count == typed.count
            ? HaniWordTypo.insertableMask(elements, known: allowUnknown ? HaniWordAutoEnglish.isKnownLatinWord : { _ in true })
            : nil
        let insertion = insertable != nil || !englishActive
        let model = HaniWordSpatialModel.standard(landscape: false)
        var alternatives = HaniWordTypo.alternatives(typed: typed, touches: [], model: model, insertion: insertion, insertable: insertable, punctuation: true)
        if protect, composing.input.count == typed.count {
            let protected = HaniWordTypo.knownLatinMask(elements, known: HaniWordAutoEnglish.isKnownLatinWord)
            alternatives = HaniWordTypo.excludingProtected(alternatives, original: typed, protected: protected)
        }
        var chosen = HaniWordTypo.choose(original: typed, alternatives: alternatives, readableLine: line, readableMargin: margin, convert: convert)
        if chosen == nil, insertion {
            chosen = HaniWordTypo.choosePair(original: typed, insertable: insertable, convert: convert)
        }
        return (chosen?.candidate.text, latin)
    }

    func testLatinInsertionAndReadableLine() throws {
        guard Self.enabled else {
            throw XCTSkip("heavy probe")
        }
        let convert = self.setup()
        let knownCount = ["python", "excel", "slack", "zoom", "github", "chrome", "safari", "linux", "docker", "figma"].filter(HaniWordAutoEnglish.isKnownLatinWord).count
        let coinedCount = ["zorvex", "kwendra", "frombel", "glimtek", "vorbix", "trelnox", "snarvik", "bloxter", "drimpel", "quastor"].filter(HaniWordAutoEnglish.isKnownLatinWord).count
        print("HANIWORD_TYPO_LATIN known_in_table=\(knownCount)/10 coined_in_table=\(coinedCount)/10")
        // 正しく打った日本語だけの文は、#9 の組の 1 つおき (242)
        let correctSentences = HaniWordTypoRateProbeTests.correct.enumerated().filter { $0.offset % 2 == 0 }.map { HaniWordTypoRateProbeTests.keys($0.element) }
        let line = 1.0
        for (name, allowUnknown, margin, protect) in [("now", false, nil, false), ("p3", false, 6.0, false), ("p4", false, nil, true), ("p3+4", false, 6.0, true), ("p1+3+4", true, 6.0, true)] as [(String, Bool, Double?, Bool)] {
            var fixed = [0, 0], wrong = [0, 0], none = [0, 0], skipped = 0
            for (keys, correctKeys) in Self.drops {
                guard HaniWordTypo.leftoverLatinCount(keys) > 0 else {
                    skipped += 1
                    continue
                }
                let target = convert(correctKeys)?.text
                let result = self.choice(keys, allowUnknown: allowUnknown, line: line, margin: margin, protect: protect, convert: convert)
                let k = result.latin ? 1 : 0
                if result.text == nil {
                    none[k] += 1
                } else if result.text == target {
                    fixed[k] += 1
                } else {
                    wrong[k] += 1
                }
            }
            var shownJapanese = 0
            for keys in correctSentences where self.choice(keys, allowUnknown: allowUnknown, line: line, margin: margin, protect: protect, convert: convert).text != nil {
                shownJapanese += 1
            }
            var shownKnown = 0, shownCoined = 0
            for (n, keys) in Self.latin.enumerated() where self.choice(keys, allowUnknown: allowUnknown, line: line, margin: margin, protect: protect, convert: convert).text != nil {
                if n < 30 { shownKnown += 1 } else { shownCoined += 1 }
            }
            print("HANIWORD_TYPO_LATIN plan=\(name) drops_latin fixed=\(fixed[1]) wrong=\(wrong[1]) none=\(none[1]) drops_other fixed=\(fixed[0]) wrong=\(wrong[0]) none=\(none[0]) readable_skipped=\(skipped) correct_ja=\(correctSentences.count) shown=\(shownJapanese) known_latin=30 shown=\(shownKnown) coined_latin=29 shown=\(shownCoined)")
        }
    }
}

/// 調べ: 読める列のまま 1 字足りない打ち方 (語の中の字を 1 つ打ち落として、残りが読めてしまう列) を、字を 1 つ足す替え方で直せるか。
/// 打ち落としの組と、正しく打った文 (日本語だけ・英字まじり) で、出た「直」と、比べた替え方の数・時間を数える。記録は HANIWORD_TYPO_READABLE の行 (数だけ)
final class HaniWordTypoReadableProbeTests: XCTestCase {
    /// 重いので、数えるときだけ true にする
    static let enabled = false
    /// 打った列・正しく打った列・型 (cv: 字のあとの字を落とした、n: ん の n を落とした)
    static let drops: [(String, String, String)] = [
        ("kiunnwomigaita", "kibunnwomigaita", "cv"),
        ("jiunngatatannda", "jibunngatatannda", "cv"),
        ("taunnnifuita", "tabunnnifuita", "cv"),
        ("kuunnwosusuida", "kubunnwosusuida", "cv"),
        ("habunnwomigaita", "hanbunnwomigaita", "n"),
        ("younngatatannda", "yobunngatatannda", "cv"),
        ("hobunnnifuita", "honbunnnifuita", "n"),
        ("robunnwosusuida", "ronbunnwosusuida", "n"),
        ("sabunnwomigaita", "sanbunnwomigaita", "n"),
        ("shibunngatatannda", "shinbunngatatannda", "n"),
        ("kaaminifuita", "kagaminifuita", "cv"),
        ("kagainifuita", "kagaminifuita", "cv"),
        ("haamiwosusuida", "hasamiwosusuida", "cv"),
        ("hasaiwosusuida", "hasamiwosusuida", "cv"),
        ("maurawomigaita", "makurawomigaita", "cv"),
        ("makuawomigaita", "makurawomigaita", "cv"),
        ("houigatatannda", "houkigatatannda", "cv"),
        ("fuoshikinifuita", "furoshikinifuita", "cv"),
        ("furoshiinifuita", "furoshikinifuita", "cv"),
        ("teukurowosusuida", "tebukurowosusuida", "cv"),
        ("tebuurowosusuida", "tebukurowosusuida", "cv"),
        ("tebukuowosusuida", "tebukurowosusuida", "cv"),
        ("suiouwomigaita", "suitouwomigaita", "cv"),
        ("jouogatatannda", "jourogatatannda", "cv"),
        ("chiitorinifuita", "chiritorinifuita", "cv"),
        ("chiriorinifuita", "chiritorinifuita", "cv"),
        ("chiritoinifuita", "chiritorinifuita", "cv"),
        ("moosashiwosusuida", "monosashiwosusuida", "cv"),
        ("monoashiwosusuida", "monosashiwosusuida", "cv"),
        ("keshiomugatatannda", "keshigomugatatannda", "cv"),
        ("keshigougatatannda", "keshigomugatatannda", "cv"),
        ("fuebakonifuita", "fudebakonifuita", "cv"),
        ("fudeakonifuita", "fudebakonifuita", "cv"),
        ("fudebaonifuita", "fudebakonifuita", "cv"),
        ("meanewomigaita", "meganewomigaita", "cv"),
        ("megaewomigaita", "meganewomigaita", "cv"),
        ("kutsushianifuita", "kutsushitanifuita", "cv"),
        ("kaawosusuida", "kasawosusuida", "cv"),
        ("naewomigaita", "nabewomigaita", "cv"),
        ("yaanngatatannda", "yakanngatatannda", "cv"),
        ("maaitanifuita", "manaitanifuita", "cv"),
        ("manaianifuita", "manaitanifuita", "cv"),
        ("shaojiwomigaita", "shamojiwomigaita", "cv"),
        ("oamagatatannda", "otamagatatannda", "cv"),
        ("otaagatatannda", "otamagatatannda", "cv"),
        ("zaunifuita", "zarunifuita", "cv"),
        ("fuinnwosusuida", "fukinnwosusuida", "cv"),
        ("taashiwomigaita", "tawashiwomigaita", "cv"),
        ("taounifuita", "taorunifuita", "cv"),
        ("haurashiwosusuida", "haburashiwosusuida", "cv"),
        ("habuashiwosusuida", "haburashiwosusuida", "cv"),
        ("yuomiwomigaita", "yunomiwomigaita", "cv"),
        ("yunoiwomigaita", "yunomiwomigaita", "cv"),
        ("kyuuugatatannda", "kyuusugatatannda", "cv"),
        ("donnbuinifuita", "donnburinifuita", "cv"),
        ("suibachiwosusuida", "suribachiwosusuida", "cv"),
        ("suriachiwosusuida", "suribachiwosusuida", "cv"),
        ("seiowomigaita", "seirowomigaita", "cv"),
        ("fuumagatatannda", "fusumagatatannda", "cv"),
        ("fusuagatatannda", "fusumagatatannda", "cv"),
        ("noennwosusuida", "norennwosusuida", "cv"),
        ("suarewomigaita", "sudarewomigaita", "cv"),
        ("sudaewomigaita", "sudarewomigaita", "cv"),
        ("uchiagatatannda", "uchiwagatatannda", "cv"),
    ]

    func testReadableInsertions() throws {
        guard Self.enabled else {
            throw XCTSkip("heavy probe")
        }
        let converter = KanaKanjiConverter.withDefaultDictionary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("haniword_typo_readable", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let options = ConvertRequestOptions(
            N_best: 10, requireJapanesePrediction: .autoMix, requireEnglishPrediction: .autoMix, keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: true, fullWidthRomanCandidate: true, halfWidthKanaCandidate: true, learningType: .nothing,
            maxMemoryCount: 0, memoryDirectoryURL: directory, sharedContainerURL: directory, textReplacer: .empty, specialCandidateProviders: [],
            typoCorrectionMode: .disabled, metadata: .init(versionString: "HaniWord tests")
        )
        var conversions = 0
        let convert: (String) -> Candidate? = { keys in
            conversions += 1
            let composing = HaniWordTypo.composing(keys)
            let results = converter.requestCandidates(composing, options: options).mainResults
            return HaniWordCandidates.firstExactReading(results, reading: composing.convertTarget) ?? results.first
        }
        let correct = HaniWordTypoRateProbeTests.correct.enumerated().filter { $0.offset % 2 == 0 }.map { HaniWordTypoRateProbeTests.keys($0.element) }
        for skip in [false, true] {
            var fixed: [String: Int] = [:], wrong: [String: Int] = [:], none: [String: Int] = [:]
            var counts: [Int] = [], times: [Double] = []
            func pick(_ typed: String) -> String? {
                let alternatives = HaniWordTypo.readableInsertions(typed, skipLongPairs: skip)
                let started = Date()
                conversions = 0
                let chosen = HaniWordTypo.choose(original: typed, alternatives: alternatives, convert: convert)
                counts.append(conversions)
                times.append(Date().timeIntervalSince(started) * 1000)
                return chosen?.candidate.text
            }
            for (typed, correctKeys, kind) in Self.drops {
                let target = convert(correctKeys)?.text
                let result = pick(typed)
                if result == nil {
                    none[kind, default: 0] += 1
                } else if result == target {
                    fixed[kind, default: 0] += 1
                } else {
                    wrong[kind, default: 0] += 1
                }
            }
            var shownJapanese = 0
            for keys in correct where pick(keys) != nil {
                shownJapanese += 1
            }
            var shownLatin = 0
            for keys in HaniWordTypoLatinProbeTests.latin where pick(keys) != nil {
                shownLatin += 1
            }
            let sortedTimes = times.sorted()
            let average = times.reduce(0, +) / Double(max(1, times.count))
            print("HANIWORD_TYPO_READABLE skipLong=\(skip) cv fixed=\(fixed["cv", default: 0]) wrong=\(wrong["cv", default: 0]) none=\(none["cv", default: 0]) n fixed=\(fixed["n", default: 0]) wrong=\(wrong["n", default: 0]) none=\(none["n", default: 0]) correct_ja=\(correct.count) shown=\(shownJapanese) latin=\(HaniWordTypoLatinProbeTests.latin.count) shown=\(shownLatin) conversions avg=\(counts.reduce(0, +) / max(1, counts.count)) max=\(counts.max() ?? 0) ms avg=\(Int(average)) p90=\(Int(sortedTimes.isEmpty ? 0 : sortedTimes[sortedTimes.count * 9 / 10])) max=\(Int(sortedTimes.last ?? 0))")
        }
    }
}
