import Foundation
import NekoCore

enum AppLanguage: Sendable {
    case english, japanese

    static let current: Self = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? .japanese : .english

    func text(_ english: String, _ japanese: String) -> String {
        self == .japanese ? japanese : english
    }

    func title(for command: Command) -> String {
        guard self == .japanese else { return command.title }
        return switch command {
        case .toggle: "NekoPane の表示を切り替える"
        case .attach: "選択したテキストを添付"
        case .send: "送信"
        case .newline: "改行"
        case .hide: "パネルを隠す"
        case .copyAndHide: "回答をコピーして閉じる"
        case .newChat: "新規会話"
        case .pin: "最前面への固定を切り替える"
        case .previous: "前の会話"
        case .next: "次の会話"
        case .palette: "コマンドパレット"
        case .settings: "設定"
        case .stop: "生成を停止"
        case .pageUp: "会話を 1 ページ上へ"
        case .pageDown: "会話を 1 ページ下へ"
        case .firstPage: "会話の先頭へ"
        case .lastPage: "最新の回答へ"
        case .chatGPT: "ChatGPT に切り替え"
        case .claude: "Claude に切り替え"
        case .ollama: "Ollama に切り替え"
        case .chooseModel: "モデルを選択"
        case .askAnother: "別の AI に質問・比較"
        }
    }
}

func localized(_ english: String, _ japanese: String) -> String {
    AppLanguage.current.text(english, japanese)
}
