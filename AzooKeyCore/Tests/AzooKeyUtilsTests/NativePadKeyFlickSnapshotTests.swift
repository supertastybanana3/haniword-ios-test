import AzooKeyUtils
@testable import KeyboardViews
import SwiftUI
import UIKit
import XCTest

/// HaniWord: iPad のキーフリックの引き具合ごとの字の見た目を PNG に残す (純正の録画 kb_m_r09.jpg と並べて見るためのもの。成否は判定しない)
@MainActor
final class NativePadKeyFlickSnapshotTests: XCTestCase {
    private func key(progress: CGFloat, metrics: NativePadKeyLabelMetrics, size: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .circular)
                .fill(progress > 0 ? Color(white: 0.89) : Color.white)
            NativePadLetterLabel(main: "w", hint: "2", textColor: .black, metrics: metrics, flickProgress: progress, keyHeight: size.height)
        }
        .frame(width: size.width, height: size.height)
    }

    func testRenderKeyFlickProgress() throws {
        let steps: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
        for (name, metrics, size) in [
            ("pad_flick_progress", NativePadKeyLabelMetrics.portrait, CGSize(width: 56, height: 55.5)),
            ("padL_flick_progress", NativePadKeyLabelMetrics.landscape, CGSize(width: 81.5, height: 73.75)),
        ] {
            let row = HStack(spacing: 10) {
                ForEach(steps, id: \.self) { progress in
                    self.key(progress: progress, metrics: metrics, size: size)
                }
            }
            .padding(9)
            .background(Color(red: 226 / 255, green: 228 / 255, blue: 232 / 255))
            .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: row)
            renderer.scale = 2
            let data = try XCTUnwrap(renderer.uiImage?.pngData())
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            if let directory = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], !directory.isEmpty {
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
            }
        }
    }
}
