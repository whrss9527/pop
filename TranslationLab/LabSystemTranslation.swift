import Foundation
import Translation

/// 验收包不创建能申请下载的会话，也不回退到其他翻译服务。
@MainActor
enum LabSystemTranslation {
    static func run(_ model: TranslationModel, revision: Int) async {
        await model.translate(revision: revision) { text in
            guard let source = model.sourceCode else {
                throw Failure.chooseSource
            }
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                let session = TranslationSession(installedSource: Locale.Language(identifier: source),
                                                 target: Locale.Language(identifier: model.targetCode))
                guard !session.canRequestDownloads, await session.isReady else { throw Failure.unavailable }
                try Task.checkCancellation()
                return try await session.translate(text).targetText
            }
            #endif
            throw Failure.unavailable
        }
    }

    private enum Failure: LocalizedError {
        case chooseSource, unavailable
        var errorDescription: String? {
            switch self {
            case .chooseSource: return "请在箭头左侧选择原文语言。"
            case .unavailable: return "仅使用已就绪的本机语言包，不会下载。"
            }
        }
    }
}
