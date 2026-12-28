// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 核心包里给界面看的文字都走这里，翻译放在 Resources/Localizable.xcstrings
func L(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}
