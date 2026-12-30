//
//  HaniWordZenzBench.swift
//  HaniWord: 同じ問いを llama.cpp と ZenzInfer に計算させ、1 回の時間と答えの違いを比べる (設定の「試し」の「速さを比べる」)。
//  問いは作り置きの短い文だけ。打った字や学習は使わない
//

import Dispatch
public import Foundation
import SwiftUtils

public enum HaniWordZenzBench {
    public struct Result: Sendable {
        /// 下書きの確かめ 1 回・候補の比べ直し 1 回の時間 (ミリ秒、真ん中の値)
        public var evaluation: (llama: Double, zenzInfer: Double)
        public var scoring: (llama: Double, zenzInfer: Double)
        /// 確かめた字の数と、そのうち次の字の 1 番が同じだった数
        public var positions: (same: Int, total: Int)
        /// 比べ直しの数と、そのうち 1 番の候補が同じだった数
        public var rankings: (same: Int, total: Int)
        /// 比べ直しの点 (候補どうしの差) の違いの最大
        public var largestScoreGap: Float
    }

    private static let questions: [(left: String, reading: String, outputs: [String])] = [
        ("", "あしたのかいぎはごごにじからです", ["明日の会議は午後二時からです", "明日の会議は午後2時からです", "あしたの会議は午後二時からです"]),
        ("駅前の店で、", "あたらしいくつをかってきました", ["新しい靴を買ってきました", "新しい靴を買って来ました", "新しいくつを買ってきました", "新しい靴をかってきました"]),
        ("", "このさかなのなまえをずかんでしらべてからこたえをかいてください", ["この魚の名前を図鑑で調べてから答えを書いてください", "この魚の名前を図鑑で調べてから答えを書いて下さい", "この魚の名前を図鑑で調べてから応えを書いてください"]),
        ("天気予報によると、", "ゆうがたからあめがつよくなるそうです", ["夕方から雨が強くなるそうです", "夕方から飴が強くなるそうです", "夕方から雨が強く成るそうです"]),
        ("", "としょかんでかりたほんをらいしゅうまでにかえさなければならない", ["図書館で借りた本を来週までに返さなければならない", "図書館で借りた本を来週迄に返さなければならない", "図書館で借りた本を来週までに帰さなければならない", "図書館でかりた本を来週までに返さなければならない"]),
        ("先生は黒板に", "ずをかいてせつめいした", ["図を描いて説明した", "図を書いて説明した", "図をかいて説明した"]),
    ]

    /// どのスレッドから呼んでもよい (数秒かかる。主のスレッドでは呼ばない)。どちらかで計算できない・ZenzInfer が重みを開けないなら nil
    public static func run(modelURL: URL, rounds: Int = 5) -> Result? {
        guard HaniWordZenzInferSwitch.isAvailable, let context = try? ZenzContext.createContext(path: modelURL.path) else {
            return nil
        }
        let before = HaniWordZenzInferSwitch.isEnabled
        defer {
            HaniWordZenzInferSwitch.isEnabled = before
        }
        let vocabSize = context.vocabSize
        var evaluationTimes: [[Double]] = [[], []]
        var scoringTimes: [[Double]] = [[], []]
        var positions = (same: 0, total: 0)
        var rankings = (same: 0, total: 0)
        var largestScoreGap: Float = 0
        // 1 周目は温め (時間に入れない)
        for round in 0 ... rounds {
            for question in Self.questions {
                let steps = [question.reading.count * 6 / 10, question.reading.count * 8 / 10, question.reading.count].map { length in
                    let prompt = ZenzPromptBuilder.candidateEvaluationPrompt(
                        input: String(question.reading.prefix(length)).toKatakana(),
                        userDictionaryPrompt: "",
                        versionDependentConfig: .v3(.init(leftSideContext: question.left, maxLeftSideContextLength: 20))
                    )
                    let output = String(question.outputs[0].prefix(question.outputs[0].count * length / question.reading.count))
                    return (prompt: context.encode(prompt, addBOS: true), output: context.encode(output, addBOS: false, addEOS: length == question.reading.count))
                }
                let candidates = question.outputs.map { context.encode($0, addBOS: false, addEOS: true) }
                var choices: [[Int]] = [[], []]
                var scores: [[Float]] = [[], []]
                for engine in round.isMultiple(of: 2) ? [0, 1] : [1, 0] {
                    HaniWordZenzInferSwitch.isEnabled = engine == 1
                    // 重みを開けずに llama.cpp に戻っていたら、同じ物どうしの比べになるので数を出さない
                    guard context.computesWithZenzInfer == (engine == 1) else {
                        return nil
                    }
                    for step in steps {
                        let tokens = step.prompt + step.output
                        let started = DispatchTime.now().uptimeNanoseconds
                        guard let logits = context.evaluationLogits(tokens: tokens, startOffset: step.prompt.count - 1) else {
                            return nil
                        }
                        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                        if round > 0 {
                            evaluationTimes[engine].append(elapsed)
                        }
                        choices[engine] += (0 ... step.output.count).map { row in
                            (0 ..< vocabSize).max { logits[row * vocabSize + $0] < logits[row * vocabSize + $1] } ?? 0
                        }
                    }
                    let started = DispatchTime.now().uptimeNanoseconds
                    guard let values = context.sequenceLogProbabilities(promptTokens: steps[2].prompt, candidates: candidates) else {
                        return nil
                    }
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                    if round > 0 {
                        scoringTimes[engine].append(elapsed)
                    }
                    scores[engine] = values
                }
                guard round == 0 else {
                    continue
                }
                positions.total += choices[0].count
                positions.same += zip(choices[0], choices[1]).filter { $0 == $1 }.count
                rankings.total += 1
                let best = scores.map { values in values.indices.max { values[$0] < values[$1] } }
                rankings.same += best[0] == best[1] ? 1 : 0
                for index in scores[0].indices {
                    largestScoreGap = max(largestScoreGap, abs((scores[0][index] - scores[0][0]) - (scores[1][index] - scores[1][0])))
                }
            }
        }
        func median(_ values: [Double]) -> Double {
            values.sorted()[values.count / 2]
        }
        return Result(
            evaluation: (median(evaluationTimes[0]), median(evaluationTimes[1])),
            scoring: (median(scoringTimes[0]), median(scoringTimes[1])),
            positions: positions,
            rankings: rankings,
            largestScoreGap: largestScoreGap
        )
    }
}
