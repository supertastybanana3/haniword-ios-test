//
//  HaniWordDomainDictionaries.swift
//  HaniWordDomains
//
//  HaniWord (iPad): 分野辞書 (専門語の辞書) と、Windows 版がいつも読む追加辞書・方言・くだけた言葉の辞書。
//  Windows 版のデータを、Windows 版と同じ道具で azooKey の辞書の形 (LOUDS) に書き出したもの (Dictionaries/。
//  出どころは UPSTREAM.txt、ライセンスは Dictionaries/LICENSE*.txt)。キーボードの拡張にだけ入れる。
//  変換器には KanaKanjiConverter.updateDomainDictionaries(directoryURL:identifiers:readingCorrectionIdentifiers:rareSpellingIdentifiers:) で渡す
//

import Foundation

public enum HaniWordDomainDictionaries {
    /// 辞書の置き場 (バンドルの Dictionaries)
    public static var directoryURL: URL? {
        #if HANIWORD_DOMAINS_FROM_ENV
        // Linux での試験 (LocalPackages/HaniWordDomainsLinux) は、置き場を環境変数で渡す
        ProcessInfo.processInfo.environment["HANIWORD_DOMAIN_DICTIONARIES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        Bundle.module.url(forResource: "Dictionaries", withExtension: nil)
        #endif
    }

    /// 置き場の名前の一覧 (domains.txt など) を読む。読めなければ空
    private static func names(_ file: String) -> [String] {
        guard let url = directoryURL?.appendingPathComponent(file, isDirectory: false),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue <= 64 << 10,
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return publishedNames(text)
    }

    /// 入っている分野の名前 (置き場の domains.txt に並ぶもの。core_ で始まる名前は除く)
    public static let publishedNames: [String] = names("domains.txt").filter { !$0.hasPrefix("core_") }
    /// いつも読む追加辞書の名前 (always.txt に並ぶもののうち core_ で始まるもの。設定ではオフにできない)
    public static let alwaysNames: [String] = names("always.txt").filter { $0.hasPrefix("core_") }
    /// 方言の言い方の辞書の名前 (dialects.txt。設定で選んだものだけ読む)
    public static let dialectNames: [String] = names("dialects.txt").filter { !$0.hasPrefix("core_") }
    /// くだけた言葉の辞書の名前 (slang.txt。今は internet = ネットスラングだけ。設定でオンにしたものだけ読む)
    public static let slangNames: [String] = names("slang.txt").filter { !$0.hasPrefix("core_") }

    /// 名前の一覧の中身から名前を取り出す (1 行 1 つ。# で始まる行は説明。名前は英小文字・数字・_ の 32 字まで、重なりは外す)。
    /// Windows 版の変換サーバーの publishedDomainNames と同じ決まり
    public static func publishedNames(_ text: String) -> [String] {
        var names: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let name = line.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasPrefix("#"), name.count <= 32,
                  name.unicodeScalars.allSatisfy({ ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "_" }),
                  !names.contains(name) else {
                continue
            }
            names.append(name)
        }
        return names
    }

    /// 分野辞書の名前 (`domain_<名前>`)。入っている分野は既定でオンで、off (設定でオフにした分野の名前) に入れた分野だけ外す。
    /// Windows 版の変換サーバーの enabledDomainIdentifiers と同じ決まり (設定 input.domains_off に当たるもの)
    public static func identifiers(off: [String], published: [String] = HaniWordDomainDictionaries.publishedNames) -> [String] {
        let off = Set(off)
        return published.filter { !off.contains($0) }.map { "domain_" + $0 }
    }

    /// 引く辞書の名前の全部。並びは Windows 版の setup_domain_dictionaries と同じ (いつも読む追加辞書 + オンの分野 + 選んだ方言 + オンのくだけた言葉)。
    /// - Parameters:
    ///   - off: 設定でオフにした分野の名前 (初期値は空 = 全部オン)
    ///   - dialects: 設定で選んだ方言の名前 (初期値は空 = 使わない。Windows 版の input.dialects)
    ///   - internetSlang: ネットスラングの辞書を使うか (初期値はオフ。Windows 版の input.internet_slang)
    public static func allIdentifiers(
        off: [String],
        dialects: [String],
        internetSlang: Bool,
        always: [String] = HaniWordDomainDictionaries.alwaysNames,
        published: [String] = HaniWordDomainDictionaries.publishedNames,
        dialectNames: [String] = HaniWordDomainDictionaries.dialectNames,
        slangNames: [String] = HaniWordDomainDictionaries.slangNames
    ) -> [String] {
        let chosenDialects = Set(dialects)
        return always.map { "domain_" + $0 }
            + identifiers(off: off, published: published)
            + dialectNames.filter { chosenDialects.contains($0) }.map { "domain_dialect_" + $0 }
            + slangNames.filter { $0 == "internet" && internetSlang }.map { "domain_slang_" + $0 }
    }

    /// 読み間違いの本来の形 (ふいんき → 雰囲気) を入れた追加辞書。変換器が引いた語に isReadingCorrection の印を付ける (Windows 版の readingCorrectionIdentifiers と同じ)
    public static func readingCorrectionIdentifiers(always: [String] = HaniWordDomainDictionaries.alwaysNames) -> Set<String> {
        Set(always.filter { $0 == "core_misreadings" }.map { "domain_" + $0 })
    }

    /// 常用外の字の表記 (嗾ける・揶揄う) を入れた追加辞書。変換器が引いた語に isRareSpelling の印を付ける (Windows 版の rareSpellingIdentifiers と同じ)
    public static func rareSpellingIdentifiers(always: [String] = HaniWordDomainDictionaries.alwaysNames) -> Set<String> {
        Set(always.filter { $0 == "core_rare_kanji" }.map { "domain_" + $0 })
    }
}
