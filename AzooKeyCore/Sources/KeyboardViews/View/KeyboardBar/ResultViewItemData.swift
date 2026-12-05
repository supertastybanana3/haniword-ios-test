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
    /// HaniWord: 読み間違いの本来の形の候補の注記 (「もしかして: 正しい読み」。候補欄に「読」の印、長押しの一覧に全文)
    var misreadingNote: String? { get }
    #if DEBUG
    func getDebugInformation() -> String
    #endif
}

public extension ResultViewItemData {
    var typoMark: Bool { false }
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
        self.resetSupplementaryCandidates()
        self.updateResult.toggle()
    }
    public mutating func setSearchResults(_ results: [any ResultViewItemData]) {
        self.searchResults = results.enumerated().map {ResultData(id: $0.offset, candidate: $0.element)}
        self.selection = nil
        self.resetSupplementaryCandidates()
    }
    public mutating func setPredictionResults(_ results: [any ResultViewItemData]) {
        self.predictionResults = results.enumerated().map {ResultData(id: $0.offset, candidate: $0.element)}
        self.selection = nil
        self.resetSupplementaryCandidates()
        self.updateResult.toggle()
    }
    public mutating func setSupplementaryCandidates(_ candidates: [any ResultViewItemData]) {
        if candidates.isEmpty {
            self.resetSupplementaryCandidates()
        } else {
            self.supplementaryCandidates = candidates.enumerated().map { ResultData(id: $0.offset, candidate: $0.element) }
        }
    }
    public mutating func resetSupplementaryCandidates() {
        self.supplementaryCandidates = []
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
            if let selection {
                min(max(0, selection + value), self.resultData.endIndex - 1)
            } else {
                0
            }
        }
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

struct ResultData: Identifiable {
    var id: Int
    var candidate: any ResultViewItemData
}
