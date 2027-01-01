//
//  ResultViewItemData.swift
//  azooKey
//
//  Created by ensan on 2023/03/24.
//  Copyright © 2023 ensan. All rights reserved.
//

import enum CustardKit.CandidateSelection
import Foundation

public enum ResultViewItemLabelStyle {
    case text(String)
    case systemImage(name: String, accessibilityLabel: String?)
}

public protocol ResultViewItemData {
    var label: ResultViewItemLabelStyle { get }
    var inputable: Bool {get}
    /// HaniWord: 隣のキーの打ち間違いを直した候補か (候補欄に「直」の印を付ける)
    var typoMark: Bool { get }
    /// HaniWord: その直しの自信が強く、候補の 1 番目に出しているか (空白で順に進むときも飛ばさない)
    var typoLeads: Bool { get }
    /// HaniWord: 読み間違いの本来の形の候補の注記 (「もしかして: 正しい読み」。候補欄に「読」の印、長押しの一覧に全文)
    var misreadingNote: String? { get }
    #if DEBUG
    func getDebugInformation() -> String
    #endif
}

public extension ResultViewItemData {
    var typoMark: Bool { false }
    var typoLeads: Bool { false }
    var misreadingNote: String? { nil }

    var textualRepresentation: String? {
        switch label {
        case .text(let value):
            return value
        case .systemImage(let name, let accessibilityLabel):
            return accessibilityLabel ?? name
        }
    }
}

public struct ResultModel {
    private(set) var results: [ResultData] = []
    private var predictionResults: [ResultData] = []
    private(set) var searchResults: [ResultData] = []
    private(set) var supplementaryCandidates: [ResultData] = []
    private(set) var updateResult: Bool = false
    private(set) var selection: Int?
    /// HaniWord: 候補の中身が替わるたびに進む番号。選択だけが替わったときは進まない
    private(set) var contentRevision = 0

    enum DisplayState: Hashable, Sendable {
        case nothing
        case results
        case predictions
    }

    /// `results`が空でない場合は`results`の表示を常に優先する
    var displayState: DisplayState {
        if !results.isEmpty {
            .results
        } else if !predictionResults.isEmpty {
            .predictions
        } else {
            .nothing
        }
    }

    var resultData: [ResultData] {
        switch displayState {
        case .results:
            results
        case .predictions:
            predictionResults
        case .nothing:
            []
        }
    }

    public var hasSupplementaryCandidates: Bool {
        !supplementaryCandidates.isEmpty
    }

    public mutating func setResults(_ results: [any ResultViewItemData]) {
        self.results = results.indices.map {ResultData(id: $0, candidate: results[$0])}
        self.predictionResults = []
        self.selection = nil
        self.contentRevision += 1
        self.resetSupplementaryCandidates()
        self.updateResult.toggle()
    }
    public mutating func setSearchResults(_ results: [any ResultViewItemData]) {
        self.searchResults = results.enumerated().map {ResultData(id: $0.offset, candidate: $0.element)}
        self.selection = nil
        self.contentRevision += 1
        self.resetSupplementaryCandidates()
    }
    public mutating func setPredictionResults(_ results: [any ResultViewItemData]) {
        self.predictionResults = results.enumerated().map {ResultData(id: $0.offset, candidate: $0.element)}
        self.selection = nil
        self.contentRevision += 1
        self.resetSupplementaryCandidates()
        self.updateResult.toggle()
    }
    public mutating func setSupplementaryCandidates(_ candidates: [any ResultViewItemData]) {
        if candidates.isEmpty {
            self.resetSupplementaryCandidates()
        } else {
            self.supplementaryCandidates = candidates.enumerated().map { ResultData(id: $0.offset, candidate: $0.element) }
            self.contentRevision += 1
        }
    }
    public mutating func resetSupplementaryCandidates() {
        guard !self.supplementaryCandidates.isEmpty else {
            return
        }
        self.supplementaryCandidates = []
        self.contentRevision += 1
    }

    /// HaniWord: previous から見て、選ばれた候補の位置だけが替わったか (選び始め・選ぶのをやめたときは含まない。キーの字などが替わるので)
    func differsOnlyInSelection(from previous: ResultModel) -> Bool {
        self.contentRevision == previous.contentRevision && (self.selection == nil) == (previous.selection == nil)
    }
    public mutating func setSelectionRequest(_ request: CandidateSelection?) {
        self.selection = switch request {
        case .none:
            nil
        case .first:
            0
        case .last:
            self.resultData.endIndex - 1
        case .exact(let value):
            min(max(0, value), self.resultData.endIndex - 1)
        case .offset(let value):
            // HaniWord: 次候補・前候補で順に進むときは、「直」「読」の印の候補を飛ばす (タップでだけ選べる。うっかり確定しない)
            Self.stepping(from: self.selection, by: value, in: self.resultData)
        }
    }

    /// HaniWord: 順に進むときに飛ばす候補 (打ち間違いを直した候補・読み間違いの本来の形の候補。1 番目に出した自信の強い直しは飛ばさない)
    static func skipsInSequence(_ candidate: any ResultViewItemData) -> Bool {
        (candidate.typoMark && !candidate.typoLeads) || candidate.misreadingNote != nil
    }

    /// selection から value 個 (正なら後ろ、負なら前) 進んだ位置。飛ばす候補は数えない。進めなければ今の位置 (無ければ頭)
    static func stepping(from selection: Int?, by value: Int, in data: [ResultData]) -> Int {
        guard !data.isEmpty else {
            return 0
        }
        guard var current = selection else {
            return data.firstIndex { !Self.skipsInSequence($0.candidate) } ?? 0
        }
        let direction = value >= 0 ? 1 : -1
        for _ in 0 ..< abs(value) {
            var next = current + direction
            while data.indices.contains(next), Self.skipsInSequence(data[next].candidate) {
                next += direction
            }
            guard data.indices.contains(next) else {
                break
            }
            current = next
        }
        return min(max(0, current), data.endIndex - 1)
    }

    public func getSelectedCandidate() -> (any ResultViewItemData)? {
        if let selection,
           self.resultData.indices.contains(selection) {
            self.resultData[selection].candidate
        } else {
            nil
        }
    }

    public func supplementaryCandidate(id: Int) -> (any ResultViewItemData)? {
        guard let index = self.supplementaryCandidates.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return self.supplementaryCandidates[index].candidate
    }
}

/// HaniWord: 選ばれた候補の位置だけを知らせる。候補を順に送るときに、候補欄だけを描き直すため
final class ResultSelectionState: ObservableObject {
    @Published private(set) var selection: Int?

    func update(_ selection: Int?) {
        if self.selection != selection {
            self.selection = selection
        }
    }
}

struct ResultData: Identifiable {
    var id: Int
    var candidate: any ResultViewItemData
}
