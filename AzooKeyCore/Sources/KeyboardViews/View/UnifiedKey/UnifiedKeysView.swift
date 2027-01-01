import CustardKit
import Foundation
import SwiftUI

public struct UnifiedKeysView<Extension: ApplicationSpecificKeyboardViewExtension, Content: View>: View {
    private let contentGenerator: (UnifiedGenericKeyView<Extension>, UnifiedPositionSpecifier) -> (Content)
    private let models: [(position: UnifiedPositionSpecifier, model: any UnifiedKeyModelProtocol<Extension>)]
    private let tabDesign: TabDependentDesign
    @State private var activeSuggestKeys: Set<String> = []

    private static func isVisible(_ position: UnifiedPositionSpecifier, tabDesign: TabDependentDesign) -> Bool {
        GridFitPositionSpecifier(
            x: Double(position.x),
            y: Double(position.y),
            width: Double(position.width),
            height: Double(position.height)
        ).intersects(
            .init(
                x: 0,
                y: 0,
                width: Double(tabDesign.horizontalKeyCount),
                height: Double(tabDesign.verticalKeyCount)
            )
        )
    }

    public init(models: [(position: UnifiedPositionSpecifier, model: any UnifiedKeyModelProtocol<Extension>)], tabDesign: TabDependentDesign, @ViewBuilder generator: @escaping (UnifiedGenericKeyView<Extension>, UnifiedPositionSpecifier) -> (Content)) {
        self.models = models.filter { Self.isVisible($0.position, tabDesign: tabDesign) }
        self.tabDesign = tabDesign
        self.contentGenerator = generator
    }

    @MainActor private func keyData(position: UnifiedPositionSpecifier) -> (position: CGPoint, size: CGSize, contentSize: CGSize, hitRect: CGRect) {
        let width = tabDesign.keyViewWidth(widthCount: position.width)
        let height = tabDesign.keyViewHeight(heightCount: position.height)
        let dx = width * 0.5 + tabDesign.keyViewWidth * position.x + tabDesign.horizontalSpacing * position.x
        let dy = height * 0.5 + tabDesign.keyViewHeight * position.y + tabDesign.verticalSpacing * position.y
        let contentWidth = width + tabDesign.horizontalSpacing
        let contentHeight = height + tabDesign.verticalSpacing
        let keyFrame = CGRect(x: dx - width / 2, y: dy - height / 2, width: width, height: height)
        var gridBounds = CGRect(x: 0, y: 0, width: tabDesign.keysWidth, height: tabDesign.keysHeight)
        // キーのタップ判定が上の候補バーにはみ出すことがあったので、ここで区切っています。
        var expandedFrame = keyFrame
            .insetBy(dx: -tabDesign.horizontalSpacing / 2, dy: -tabDesign.verticalSpacing / 2)
        if Design.usesNativePadMetrics(context: tabDesign.layoutContext),
           position.y + position.height >= tabDesign.verticalKeyCount {
            // iPad の純正の寸法では最下段の下に約 26pt の余白があるので、そこも最下段のキーとして押せるようにする
            expandedFrame.size.height = max(expandedFrame.height, gridBounds.maxY - expandedFrame.minY)
        }
        if Design.usesNativePadMetrics(context: tabDesign.layoutContext) {
            // HaniWord: 利用者の押す位置のくせの分だけ、字のキーどうしの境目をずらす (見た目は動かさない)
            let areas = tabDesign.layoutContext.orientation == .horizontal ? HaniWordHitAreaStore.landscape : HaniWordHitAreaStore.portrait
            if let edges = areas?.edges(column: Double(position.x), row: Double(position.y), width: Double(position.width)) {
                if position.y < 0.01 {
                    // 1 段目の上は候補の列なので、ふだんはキーの上端で区切る。上寄りに押すくせのある人だけ、候補の列の下の余白までキーにする
                    expandedFrame.origin.y = keyFrame.minY
                    expandedFrame.size.height -= tabDesign.verticalSpacing / 2
                    gridBounds = gridBounds.insetBy(dx: 0, dy: -HaniWordHitAreas.barMargin)
                    gridBounds.size.height -= HaniWordHitAreas.barMargin
                }
                expandedFrame = HaniWordHitAreas.moved(expandedFrame, by: edges, keySize: keyFrame.size)
            } else if HaniWordHitAreas.isDeleteKey(column: Double(position.x), row: Double(position.y), width: Double(position.width)) {
                // 削除キーの真上は、候補の列の下の余白もいつも削除キーにする (候補の字のある所は候補のまま)
                let bottom = expandedFrame.maxY
                expandedFrame.origin.y = keyFrame.minY - HaniWordHitAreas.barMargin
                expandedFrame.size.height = bottom - expandedFrame.minY
                gridBounds = gridBounds.insetBy(dx: 0, dy: -HaniWordHitAreas.barMargin)
                gridBounds.size.height -= HaniWordHitAreas.barMargin
            }
        }
        let hitFrame = expandedFrame.intersection(gridBounds)
        let hitRect = hitFrame.isNull ? .zero : hitFrame.offsetBy(dx: -keyFrame.minX, dy: -keyFrame.minY)
        return (CGPoint(x: dx, y: dy), CGSize(width: width, height: height), CGSize(width: contentWidth, height: contentHeight), hitRect)
    }

    public var body: some View {
        ZStack {
            ForEach(models, id: \.position) { item in
                let info = keyData(position: item.position)
                let keyID = "\(item.position.x)-\(item.position.y)"
                let keyView = UnifiedGenericKeyView<Extension>(model: item.model, tabDesign: tabDesign, size: info.size, isSuggesting: Binding(
                    get: { activeSuggestKeys.contains(keyID) },
                    set: { newValue in if newValue { activeSuggestKeys.insert(keyID) } else { activeSuggestKeys.remove(keyID) } }
                ), hitRect: info.hitRect, isTrailingHalf: item.position.x + item.position.width / 2 > tabDesign.horizontalKeyCount / 2)
                contentGenerator(keyView, item.position)
                    .zIndex(activeSuggestKeys.contains(keyID) ? 1 : 0)
                    .frame(width: info.contentSize.width, height: info.contentSize.height)
                    .contentShape(Rectangle())
                    .position(x: info.position.x, y: info.position.y)
            }
        }
        .frame(width: tabDesign.keysWidth, height: tabDesign.keysHeight)
    }
}
