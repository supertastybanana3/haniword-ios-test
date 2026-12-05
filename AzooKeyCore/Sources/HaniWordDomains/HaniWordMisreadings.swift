//
//  HaniWordMisreadings.swift
//  HaniWord: 読み間違いの「もしかして」と読みのゆれ (Dictionaries/misreading_candidates.tsv。Windows 版の変換サーバーの misuse.swift の
//  misreading_candidates.tsv の扱いの写し。Windows 版は文字列の一覧に、iPad 版は候補の一覧に同じ決まりで足す)。
//  - 3 列目 (正しい読み) のある行 (読み間違い): 一覧に無ければ 4 番目に足す (件数が少なければ後ろ。1 番目には出さない)。
//    もう一覧にあれば動かさない。どちらも候補に注記「もしかして: 正しい読み」を付ける
//  - 4 列目が「後」の行 (誤った読みが強い語の読みでもある): 4 番目でなく一覧の後ろに注記つきで足す
//  - 3 列目の無い行 (読みのゆれ): 一覧に無ければ後ろに足す。注記は付けない
//  - 打った読みの後ろが助詞なら、助詞を除いた読みで引き、形の後ろに助詞を付け直す
//

import Foundation

public enum HaniWordMisreadings {
    public struct Correction: Equatable, Sendable {
        public let form: String
        public let correct: String
        /// 4 列目が「後」: 4 番目でなく一覧の後ろに足す
        public var atEnd: Bool

        public init(form: String, correct: String, atEnd: Bool) {
            self.form = form
            self.correct = correct
            self.atEnd = atEnd
        }
    }

    public struct Table: Equatable, Sendable {
        /// 3 列目のある行 (読み間違い)
        public var corrections: [String: [Correction]] = [:]
        /// 3 列目の無い行 (読みのゆれ)
        public var back: [String: [String]] = [:]

        public init() {}
    }

    /// 表を読むときの上限 (Windows 版の misreadingLimits と同じ)
    static let maxBytes = 1 << 20
    static let maxLines = 10_000
    static let columns = 2...4
    static let maxFieldLength = 100

    /// 足す位置 (0 から数えて 3 = 4 番目。Windows 版の misreadingInsertPosition と同じ)
    public static let insertPosition = 3

    /// 読み間違いの行を引くときに、打った読みの後ろから外して形の後ろに付け直す助詞 (長いものから。Windows 版の misreadingTails と同じ)
    public static let tails = ["から", "まで", "より", "には", "では", "とは", "への", "での", "との", "は", "が", "を", "に", "へ", "と", "で", "の", "も", "や"]

    /// バンドルの表 (Dictionaries/misreading_candidates.tsv)。読めなければ空
    public static let table: Table = {
        guard let url = HaniWordDomainDictionaries.directoryURL?.appendingPathComponent("misreading_candidates.tsv", isDirectory: false),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return Table()
        }
        return parse(text)
    }()

    /// 表の中身を読む (Windows 版の BoundedTable.rows と misreadingCandidates(rows:) と同じ決まり:
    /// # で始まる行と空行・タブ以外の制御文字を含む行・欄の数が 2〜4 でない行・100 字を超える欄のある行は捨て、10,000 行で止める)
    public static func parse(_ text: String) -> Table {
        var table = Table()
        var taken = 0
        for line in text.split(whereSeparator: \.isNewline) {
            if taken >= maxLines {
                break
            }
            if line.hasPrefix("#") || line.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\t" }) {
                continue
            }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.contains(parts.count), parts.allSatisfy({ $0.count <= maxFieldLength }) else {
                continue
            }
            taken += 1
            guard !parts[0].isEmpty, !parts[1].isEmpty else {
                continue
            }
            let correct = parts.count > 2 ? parts[2] : ""
            if correct.isEmpty {
                if !(table.back[parts[0]] ?? []).contains(parts[1]) {
                    table.back[parts[0], default: []].append(parts[1])
                }
            } else if !(table.corrections[parts[0]] ?? []).contains(where: { $0.form == parts[1] }) {
                table.corrections[parts[0], default: []].append(.init(form: parts[1], correct: correct, atEnd: parts.count > 3 && parts[3] == "後"))
            }
        }
        return table
    }

    /// 打った読み (ひらがな) に当たる読み間違いの行 (形は助詞を付け直したもの)。読みそのものの行が無ければ、後ろの助詞を外した読みで引く
    public static func corrections(reading: String, table: Table = Self.table) -> [Correction] {
        if let found = table.corrections[reading] {
            return found
        }
        for tail in tails where reading.count > tail.count && reading.hasSuffix(tail) {
            if let found = table.corrections[String(reading.dropLast(tail.count))] {
                return found.map { .init(form: $0.form + tail, correct: $0.correct, atEnd: $0.atEnd) }
            }
        }
        return []
    }

    /// 候補の一覧 items に、読みのゆれの形を後ろに足し (無いときだけ)、読み間違いの本来の形を 4 番目 (「後」の行は後ろ) に足す (無いときだけ)。
    /// Windows 版の appendingMisreadings・insertingMisreadingCorrections と同じ。text は候補の表記、make は足す形から候補を作る
    public static func inserting<Item>(_ items: [Item], reading: String, table: Table = Self.table,
                                       text: (Item) -> String, make: (String) -> Item) -> [Item] {
        var result = items
        var texts = Set(items.map(text))
        for form in table.back[reading] ?? [] where !texts.contains(form) {
            result.append(make(form))
            texts.insert(form)
        }
        var position = min(max(1, insertPosition), result.count)
        var atEnd: [Item] = []
        for correction in corrections(reading: reading, table: table) where !texts.contains(correction.form) {
            texts.insert(correction.form)
            if correction.atEnd {
                atEnd.append(make(correction.form))
            } else {
                result.insert(make(correction.form), at: min(position, result.count))
                position += 1
            }
        }
        return result + atEnd
    }

    /// 読み間違いの本来の形の候補の注記 (「もしかして: 正しい読み」。当たらなければ nil)。一覧にもとからあった同じ表記の候補にも付ける
    public static func note(for text: String, reading: String, table: Table = Self.table) -> String? {
        corrections(reading: reading, table: table).first { $0.form == text }.map { "もしかして: " + $0.correct }
    }

    /// 打った読みが表のどこかに当たるか (当たらなければ一覧を作り直さない)
    public static func matches(reading: String, table: Table = Self.table) -> Bool {
        table.back[reading] != nil || !corrections(reading: reading, table: table).isEmpty
    }
}
