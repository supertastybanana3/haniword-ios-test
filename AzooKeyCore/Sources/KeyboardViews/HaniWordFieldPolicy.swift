//
//  HaniWordFieldPolicy.swift
//  HaniWord: 入力欄の種類 (textContentType) ごとの、始めのタブと学習の決まり。
//  ユーザー名・パスワード・メールアドレスの欄は英字のタブで始め、ワンタイムコード・カードの番号の欄は数字のキーボードで始める。
//  どれも学習しない (候補の学習・確定のあとの予測の学習・英字の打ち分けの学習)。
//  始めのタブは一時の切り替え (keyboardType の .URL・.numberPad と同じ)。利用者が自分でタブを替えたらそれに従う
//

/// 入力欄の種類 (UITextContentType のうち、この決まりで見るもの)
public enum HaniWordFieldKind: Sendable, Equatable {
    case username
    case password
    case newPassword
    case emailAddress
    case oneTimeCode
    case creditCardNumber
    case creditCardSecurityCode
    case creditCardExpiration
}

public enum HaniWordFieldPolicy {
    public enum StartTab: Sendable, Equatable {
        case latin
        case numberPad
    }

    public struct Rule: Sendable, Equatable {
        public let tab: StartTab
        public let learns: Bool
    }

    /// 欄の種類の決まり (nil はふつうの欄: 今のタブのまま、学習する)
    public static func rule(_ kind: HaniWordFieldKind?) -> Rule? {
        switch kind {
        case .username, .password, .newPassword, .emailAddress:
            return Rule(tab: .latin, learns: false)
        case .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .creditCardExpiration:
            return Rule(tab: .numberPad, learns: false)
        case nil:
            return nil
        }
    }

    /// 今の欄で学習してよいか (VariableStates が欄の種類を受け取るたびに置く。キーボードの入力の道が学習に書く前に見る)
    nonisolated(unsafe) public static var currentFieldLearns = true
}
