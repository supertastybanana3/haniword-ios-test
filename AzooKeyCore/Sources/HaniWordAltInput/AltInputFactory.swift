//
//  AltInputFactory.swift
//  HaniWord: 1 段目の左のキーで切り替える入力の道を作る所。この組み立てには中身が入っていないので、作る物は無い
//

import HaniWordAltInputCore

public enum HaniWordAltInputFactory {
    @MainActor public static func make(host _: any AltInputHost) -> (any AltInputHandler)? {
        nil
    }
}
