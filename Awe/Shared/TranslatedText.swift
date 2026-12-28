// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 原文下面接一行译文。开关关着时，只有在菜单里点过「翻译」的原文才会译
struct TranslatedText: View {
    enum Kind { case title, comment }

    let text: String
    let kind: Kind
    let style: AnyShapeStyle
    @State private var result: String?

    init(_ text: String, kind: Kind, style: AnyShapeStyle = AnyShapeStyle(HierarchicalShapeStyle.secondary)) { self.text = text; self.kind = kind; self.style = style }

    var body: some View {
        let t = Translator.shared
        let auto = kind == .title ? t.translatesTitles : t.translatesComments
        let on = t.wants(text, auto: auto)
        Group {
            if on, let result {
                Text("\(Image(systemName: "character.bubble")) \(result)")
                    .foregroundStyle(style).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .task(id: "\(on)|\(t.target)|\(text)") {
            result = nil
            guard on else { return }
            result = await t.translate(text)
        }
    }
}

/// 菜单里的「翻译 / 隐藏译文」
struct TranslateButton: View {
    let text: String
    let kind: TranslatedText.Kind

    var body: some View {
        let t = Translator.shared
        if !(kind == .title ? t.translatesTitles : t.translatesComments) {
            Button(t.forced.contains(text) ? String(localized: "隐藏译文") : String(localized: "翻译"), systemImage: "translate") { t.toggleForced(text) }
        }
    }
}
