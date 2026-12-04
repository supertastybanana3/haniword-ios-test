//
//  HaniWordDomainDictionaries.swift
//  HaniWordDomains
//
//  HaniWord (iPad): 分野辞書 (専門語の辞書)。Windows 版の分野辞書を、Windows 版と同じ道具で azooKey の辞書の形 (LOUDS) に書き出したもの (Dictionaries/。
//  出どころは UPSTREAM.txt、ライセンスは Dictionaries/LICENSE.txt)。キーボードの拡張にだけ入れる。
//  変換器には KanaKanjiConverter.updateDomainDictionaries(directoryURL:identifiers:) で渡す
//

import Foundation

public enum HaniWordDomainDictionaries {
    /// 分野辞書の置き場 (バンドルの Dictionaries)
    public static var directoryURL: URL? {
        #if HANIWORD_DOMAINS_FROM_ENV
        // Linux での試験 (LocalPackages/HaniWordDomainsLinux) は、置き場を環境変数で渡す
        ProcessInfo.processInfo.environment["HANIWORD_DOMAIN_DICTIONARIES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        Bundle.module.url(forResource: "Dictionaries", withExtension: nil)
        #endif
    }

    /// 入っている分野の名前 (置き場の domains.txt に並ぶもの)。読めなければ空
    public static let publishedNames: [String] = {
        guard let url = directoryURL?.appendingPathComponent("domains.txt", isDirectory: false),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue <= 64 << 10,
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return publishedNames(text)
    }()

    /// domains.txt の中身から分野の名前を取り出す (1 行 1 つ。# で始まる行は説明。名前は英小文字・数字・_ の 32 字まで、重なりは外す)。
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

    /// 引く分野辞書の名前 (`domain_<名前>`)。入っている分野は既定でオンで、off (設定でオフにした分野の名前) に入れた分野だけ外す。
    /// Windows 版の変換サーバーの enabledDomainIdentifiers と同じ決まり (設定 input.domains_off に当たるもの)
    public static func identifiers(off: some Sequence<String>, published: [String] = publishedNames) -> [String] {
        let off = Set(off)
        return published.filter { !off.contains($0) }.map { "domain_" + $0 }
    }
}
