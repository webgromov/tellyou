import Foundation

/// The language of the panel, of the answers and of the voice. English is what the code is
/// written in; every other language is a file in `Languages/`, keyed by the English text.
enum Lang {
    /// Code, the name people of that language know it by, the name a model is told, a locale.
    static let all: [(code: String, name: String, english: String, locale: String)] = [
        ("en", "English", "English", "en-US"),
        ("es", "Español", "Spanish", "es-ES"),
        ("de", "Deutsch", "German", "de-DE"),
        ("fr", "Français", "French", "fr-FR"),
        ("pt", "Português", "Portuguese", "pt-BR"),
        ("it", "Italiano", "Italian", "it-IT"),
        ("nl", "Nederlands", "Dutch", "nl-NL"),
        ("pl", "Polski", "Polish", "pl-PL"),
        ("tr", "Türkçe", "Turkish", "tr-TR"),
        ("uk", "Українська", "Ukrainian", "uk-UA"),
        ("ru", "Русский", "Russian", "ru-RU"),
        ("ja", "日本語", "Japanese", "ja-JP"),
        ("ko", "한국어", "Korean", "ko-KR"),
        ("zh", "中文", "Chinese", "zh-CN"),
        ("hi", "हिन्दी", "Hindi", "hi-IN"),
    ]

    /// The one picked in the settings; until then the Mac's own if it is on the list, else English.
    static var code: String {
        if let picked = UserDefaults.standard.string(forKey: "language"), all.contains(where: { $0.code == picked }) {
            return picked
        }
        let own = String((Locale.preferredLanguages.first ?? "en").prefix(2))
        return all.contains { $0.code == own } ? own : "en"
    }

    static var english: String { all.first { $0.code == code }!.english }
    static var locale: String { all.first { $0.code == code }!.locale }

    nonisolated(unsafe) private static var loaded: (code: String, table: [String: String]) = ("en", [:])

    static func text(_ key: String) -> String {
        let code = code
        guard code != "en" else { return key }
        if loaded.code != code {
            let file = Bundle.main.resourceURL?.appendingPathComponent("Languages/\(code).json")
            let table = file.flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]
            loaded = (code, table ?? [:])
        }
        return loaded.table[key] ?? key
    }
}

/// The text in the user's language. `%@` in it stands for the values that follow.
func t(_ key: String, _ values: CVarArg...) -> String {
    let text = Lang.text(key)
    return values.isEmpty ? text : String(format: text, arguments: values)
}
