//
//  ContactView.swift
//  MainApp
//
//  Created by ensan on 2020/11/19.
//  Copyright © 2020 ensan. All rights reserved.
//

import SwiftUI

struct ContactView: View {
    var body: some View {
        Form {
            // HaniWord: この版は azooKey をもとにした HaniWord の試作。azooKey の作者の窓口への問い合わせ・単語の提案は出さない
            Section {
                Text("この版は azooKey をもとにした HaniWord の試作です。azooKey の作者への問い合わせや単語の提案は、この版からは送れません。サポートはありません。")
            }
        }
        .multilineTextAlignment(.leading)
        .navigationBarTitle(Text("お問い合わせ"), displayMode: .inline)

    }
}
