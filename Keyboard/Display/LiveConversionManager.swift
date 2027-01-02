//
//  LiveConversionManager.swift
//  Keyboard
//
//  Created by ensan on 2022/12/30.
//  Copyright © 2022 ensan. All rights reserved.
//

import AzooKeyUtils
import Foundation
import HaniWordEnglish
import KanaKanjiConverterModule
import SwiftUtils

// ライブ変換を管理するためのクラス
final class LiveConversionManager {
    init(enabled: Bool) {
        self.enabled = enabled
    }
    var enabled = false

    private(set) var isFirstClauseCompletion: Bool = false
    // 現在ディスプレイに表示されている候補
    private(set) var lastUsedCandidate: Candidate?
    /// HaniWord: 最後の 1 字の語を入力欄でだけひらがなにしたとき (青空絵 → 青空え)、もとの候補の字。直していなければ nil
    private(set) var textBeforeSoftening: String?
    private var headClauseCandidateHistories: [[Candidate]] = []
    /// HaniWord: 打ちかけのローマ字が無かった最後の打鍵の (読み, ライブ変換で出した候補)。打ちかけの字があるあいだは、これに字を付けて出す
    private var lastSettledLiveConversion: (reading: String, candidate: Candidate)?

    /// HaniWord: 打ちかけのローマ字 (かk の k) を変換に渡さず、後ろにそのまま見せる (Windows 版のライブ変換と同じ)。
    /// false で azooKey のもとの動き (打ちかけの子音を見込んだ候補 (書く) を出し、k が消える)。試験で比べるためのもの
    nonisolated(unsafe) static var keepsPendingRomanTail = true

    /// HaniWord: ライブ変換に出す候補は、読みが打った読みとちょうど同じもの (azooKey のもとは読みの字数が同じもの。AI の誤り直しで
    /// うつので → ウツボで のように読みの違う候補が出ていた)。false でもとの動き (試験で比べるためのもの)
    nonisolated(unsafe) static var prefersExactReading = true

    @MainActor func stopComposition() {
        self.lastSettledLiveConversion = nil
        self.lastUsedCandidate = nil
        self.textBeforeSoftening = nil
        @KeyboardSetting(.liveConversion) var enabled
        self.enabled = enabled
        self.headClauseCandidateHistories = []
    }

    func updateAfterFirstClauseCompletion() {
        // ここはどうにかしたい
        self.lastUsedCandidate = nil
        self.lastSettledLiveConversion = nil
        // フラグを戻す
        self.isFirstClauseCompletion = false
        // 最初を落とす
        if !headClauseCandidateHistories.isEmpty {
            headClauseCandidateHistories.removeFirst()
        }
    }

    private func updateHistories(newCandidate: Candidate, firstClauseCandidates: [Candidate]) {
        var data = newCandidate.data[...]
        var count = 0
        while !data.isEmpty {
            var clause = Candidate.makePrefixClauseCandidate(data: data)
            // ローマ字向けに補正処理を入れる
            if count == 0, let first = firstClauseCandidates.first(where: {$0.text == clause.text}) {
                clause.composingCount = first.composingCount
            }
            if self.headClauseCandidateHistories.count <= count {
                self.headClauseCandidateHistories.append([clause])
            } else {
                self.headClauseCandidateHistories[count].append(clause)
            }
            data = data.dropFirst(clause.data.count)
            count += 1
        }
    }

    /// かな漢字変換結果を受け取ってライブ変換状態の更新を行う関数
    ///  - Returns: ライブ変換で表示するテキスト
    func updateWithNewResults(_ composingText: ComposingText, _ candidates: [Candidate], firstClauseResults: [Candidate], convertTargetCursorPosition: Int, convertTarget: String) -> String {
        // TODO: 最後の1単語のライブ変換を抑制したい
        // TODO: ローマ字入力中に最後の単語が優先される問題
        // HaniWord: 打ちかけのローマ字 (かk の k) があるときは、変換器が先を見込んだ候補 (書く) を使わない。
        // 前の打鍵で出した読みの変換に、打ちかけの字をそのまま付ける (わたしh → 私h。Windows 版のライブ変換と同じ)
        let pendingTail = Self.keepsPendingRomanTail ? HaniWordAutoEnglish.pendingRomanTail(of: composingText) : ""
        var candidate: Candidate
        if !pendingTail.isEmpty {
            candidate = self.candidateKeepingPendingTail(composingText, convertTarget: convertTarget, tail: pendingTail, candidates: firstClauseResults + candidates)
        } else if convertTargetCursorPosition > 1, let firstCandidate = Self.liveCandidate(from: candidates, convertTarget: convertTarget) {
            candidate = firstCandidate
        } else {
            candidate = .init(text: convertTarget, value: 0, composingCount: .inputCount(composingText.input.count), lastMid: MIDData.一般.mid, data: [.init(ruby: convertTarget.toKatakana(), cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: 0)])
        }
        let textBeforeSoftening = candidate.text
        self.adjustCandidate(candidate: &candidate, candidates: candidates)
        self.textBeforeSoftening = candidate.text == textBeforeSoftening ? nil : textBeforeSoftening
        debug("Live Conversion:", candidate)
        if pendingTail.isEmpty {
            self.lastSettledLiveConversion = convertTargetCursorPosition > 0 ? (convertTarget, candidate) : nil
        }

        // カーソルなどを調整する
        if convertTargetCursorPosition > 0 {
            self.setLastUsedCandidate(candidate, firstClauseCandidates: firstClauseResults)
            return candidate.text
        } else {
            self.setLastUsedCandidate(nil)
            return ""
        }
    }

    /// HaniWord: 仮表示の候補をそのまま出す (清書した前のほうを残した候補)。打ちかけの子音を付けるときの元としても覚える
    func setDraft(_ candidate: Candidate, convertTarget: String, firstClauseCandidates: [Candidate], candidates: [Candidate]) -> String {
        var candidate = candidate
        self.adjustCandidate(candidate: &candidate, candidates: candidates)
        self.textBeforeSoftening = nil
        self.lastSettledLiveConversion = (convertTarget, candidate)
        self.setLastUsedCandidate(candidate, firstClauseCandidates: firstClauseCandidates)
        return candidate.text
    }

    /// HaniWord: 自信の強い打ち間違いの直しを入力欄に見せる (確定でこの字になる)。次に打てば、打った列の変換からやり直す (覚えの側は替えない)
    func showCorrection(_ candidate: Candidate) -> String {
        self.lastUsedCandidate = candidate
        return candidate.text
    }

    /// ライブ変換に出す候補 (HaniWord: 読みがちょうど同じ最初の候補。無ければ読みのかなのまま)
    static func liveCandidate(from candidates: [Candidate], convertTarget: String) -> Candidate? {
        if Self.prefersExactReading {
            return HaniWordCandidates.firstExactReading(candidates, reading: convertTarget)
        }
        return candidates.first(where: {$0.data.map {$0.ruby}.joined().count == convertTarget.count && !HaniWordKaomoji.containsKaomoji($0)})
    }

    /// HaniWord: 打ちかけのローマ字 tail を末尾にそのまま見せる候補。前の部分は、打ちかけの字が無かった最後の打鍵のライブ変換
    /// (読みが同じとき)。違えば (ん が次の子音でできた かんj など)、今の候補のうち読みがちょうど前の部分のもの、それも無ければ読みのかなのまま
    private func candidateKeepingPendingTail(_ composingText: ComposingText, convertTarget: String, tail: String, candidates: [Candidate]) -> Candidate {
        let reading = String(convertTarget.dropLast(tail.count))
        let tailElement = DicdataElement(word: tail, ruby: tail, cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: 0)
        let base: Candidate?
        if reading.isEmpty {
            base = nil
        } else if let settled = self.lastSettledLiveConversion, settled.reading == reading {
            base = settled.candidate
        } else if let found = candidates.first(where: { $0.data.map(\.ruby).joined() == reading.toKatakana() && !HaniWordKaomoji.containsKaomoji($0) }) {
            var found = found
            self.adjustCandidate(candidate: &found, candidates: candidates)
            base = found
        } else {
            base = .init(text: reading, value: 0, composingCount: .surfaceCount(reading.count), lastMid: MIDData.一般.mid, data: [.init(word: reading, ruby: reading.toKatakana(), cid: CIDData.一般名詞.cid, mid: MIDData.一般.mid, value: 0)])
        }
        return .init(
            text: (base?.text ?? "") + tail,
            value: base?.value ?? 0,
            composingCount: .inputCount(composingText.input.count),
            lastMid: MIDData.一般.mid,
            data: (base?.data ?? []) + [tailElement]
        )
    }

    /// `lastUsedCandidate`を更新する関数
    func setLastUsedCandidate(_ candidate: Candidate?, firstClauseCandidates: [Candidate] = []) {
        if let candidate {
            // 削除や置換ではなく付加的な変更である場合に限って更新を実施したい。
            let diff: Int
            if let lastUsedCandidate {
                let lastLength = lastUsedCandidate.data.reduce(0) {$0 + $1.ruby.count}
                let newLength = candidate.data.reduce(0) {$0 + $1.ruby.count}
                diff = newLength - lastLength
            } else {
                diff = 1
            }
            self.lastUsedCandidate = candidate
            // 追加である場合
            if diff > 0 {
                self.updateHistories(newCandidate: candidate, firstClauseCandidates: firstClauseCandidates)
            } else if diff < 0 {
                // 削除の場合には最後尾のログを1つ落とす。
                self.headClauseCandidateHistories.mutatingForEach {
                    _ = $0.popLast()
                }
            } else {
                // 置換の場合には更新を追加で入れる。
                self.headClauseCandidateHistories.mutatingForEach {
                    _ = $0.popLast()
                }
                self.updateHistories(newCandidate: candidate, firstClauseCandidates: firstClauseCandidates)
            }
        } else {
            self.lastUsedCandidate = nil
            self.headClauseCandidateHistories = []
            self.lastSettledLiveConversion = nil
        }
    }

    /// 条件に応じてCandidateを微調整するための関数
    /// HaniWord: カタカナの続き (エ + モ) の最後の 1 字は、ひらがなにした形が候補の一覧 candidates にあるときだけ直す
    func adjustCandidate(candidate: inout Candidate, candidates: [Candidate]) {
        if let last = candidate.data.last, last.ruby.count < 2, !HaniWordLiveStaging.keepsLastKatakana(candidate.data, candidates: candidates) {
            let ruby_hira = last.ruby.toHiragana()
            let newElement = DicdataElement(word: ruby_hira, ruby: last.ruby, lcid: last.lcid, rcid: last.rcid, mid: last.mid, value: last.adjustedData(0).value(), adjust: last.adjust)
            var newCandidate = Candidate(text: candidate.data.dropLast().map {$0.word}.joined() + ruby_hira, value: candidate.value, composingCount: candidate.composingCount, lastMid: candidate.lastMid, data: candidate.data.dropLast() + [newElement])
            newCandidate.parseTemplate()
            debug(candidate, newCandidate)
            candidate = newCandidate
        }
    }

    /// 最初の文節を確定して良い場合Candidateを返す関数
    /// - warning:
    ///   この関数を呼んで結果を得た場合、必ずそのCandidateで確定処理を行う必要がある。
    @MainActor func candidateForCompleteFirstClause() -> Candidate? {
        @KeyboardSetting(.automaticCompletionStrength) var strength
        guard let history = headClauseCandidateHistories.first else {
            return nil
        }
        if history.count < strength.threshold {
            return nil
        }

        // 過去十分な回数変動がなければ、prefixを確定して良い
        debug("History", history)
        let texts = history.suffix(strength.threshold).mapSet { $0.text }
        if texts.count == 1 {
            self.isFirstClauseCompletion = true
            return history.last!
        } else {
            return nil
        }
    }
}
