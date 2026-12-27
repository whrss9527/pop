import Foundation

/// 首个片段立即显示。随后只保留一份最新全文，每 40 ms 最多安排一次渲染。
/// 末尾即使停顿也能刷新，完成和取消时由调用者直接处理最终状态。
@MainActor
final class TranslationStreamBuffer {
    private(set) var text = ""
    private var flush: Task<Void, Never>?
    private let publish: (String) -> Void

    init(publish: @escaping (String) -> Void) {
        self.publish = publish
    }

    func append(_ piece: String) {
        guard !piece.isEmpty else { return }
        let first = text.isEmpty
        text += piece
        if first {
            publish(text)
        } else if flush == nil {
            flush = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.flush = nil
                self.publish(self.text)
            }
        }
    }

    func cancel() {
        flush?.cancel()
        flush = nil
    }
}
