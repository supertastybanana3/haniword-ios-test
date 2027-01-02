import Foundation

/// HaniWord: 打った読みを 1 か所替えた読み
public struct HaniWordReadingAlternative: Sendable, Equatable {
    public init(reading: String, prior: Double) {
        self.reading = reading
        self.prior = prior
    }

    /// 替えた読み (かな。英字はそのまま)
    public var reading: String
    /// 押した位置から見た替えやすさ (対数。大きいほど起きやすい)
    public var prior: Double
}

extension KanaKanjiConverter {
    /// HaniWord: 替えた読みのそれぞれが、打った読み typed よりどれだけ自然か (zenz が読みを 1 字ずつ書く対数確率の和の差)。
    /// 起きやすさと自然さの見込みで limit 個に絞って計算し、絞った物の番号と差を返す。AI を使わない設定・モデルが無い・途中でやめたときは nil。
    /// 打った読みを 1 度読ませたときの見込みが、どれも floor に届かなければ、残りを計算せずに空で返す。
    /// 変換の覚え (格子・前の答え) には触らない
    public func readingGains(
        typed: String,
        alternatives: [HaniWordReadingAlternative],
        limit: Int = 16,
        floor: Double = -.infinity,
        options: ConvertRequestOptions,
        cancellation: HaniWordConversionCancellation? = nil
    ) -> [(index: Int, gain: Double)]? {
        guard options.zenzaiMode.enabled, !typed.isEmpty, !alternatives.isEmpty, cancellation?.isCancelled != true,
              let zenz = self.getModel(modelURL: options.zenzaiMode.weightURL) else {
            return nil
        }
        let gains = zenz.readingGains(
            leftSideContext: "",
            typed: typed,
            alternatives: alternatives.map { ($0.reading, $0.prior) },
            limit: limit,
            floor: floor,
            cancellation: cancellation
        )
        return cancellation?.isCancelled == true ? nil : gains?.map { ($0.index, Double($0.gain)) }
    }
}
