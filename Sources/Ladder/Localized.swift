import Foundation

/// 界面文字，跟随系统语言。中文原文就是键，英文在 `Resources/en.lproj/Localizable.strings`。
func tr(_ key: String, _ args: CVarArg...) -> String {
    let s = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    return args.isEmpty ? s : String(format: s, locale: .current, arguments: args)
}
