import AppKit

/// 只设置 Lab 自己的 NSTextView 范围，不发送输入事件。通过真实的 AppKit 通知更新输入。
@MainActor
enum LabSelectionChecks {
    private static let soft = LabState.wrapperSamples[2].source
    private static let snake = "snake_case"

    private static func word(in reader: SampleReader) -> NSRange {
        let expected = (reader.string as NSString).range(of: snake)
        let inside = NSRange(location: expected.location + 3, length: 0)
        let range = reader.selectionRange(forProposedRange: inside, granularity: .selectByWord)
        precondition(range == expected, "unexpected word boundary")
        return range
    }

    static func verify(host: NSView, state: LabState) async {
        guard let reader = state.reader, !state.live else { fatalError("missing offline sample reader") }
        let range = word(in: reader)
        state.choose(soft)
        state.open(dictionary: false)
        await state.waitForCard()
        guard let previous = state.model else { fatalError("missing previous card") }
        previous.start()
        await previous.waitUntilFinished()
        precondition(previous.text == soft && previous.translatedText != nil)
        host.layoutSubtreeIfNeeded()
        let origin = reader.visibleRect.origin
        let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
        reader.setSelectedRange(range)
        await state.waitForCard()
        precondition(state.selected == snake && state.model?.text == snake && state.model?.showsDictionary == true)
        state.open(dictionary: false)
        await state.waitForCard()
        precondition(state.model?.text == snake && state.model?.input == "snake case")
        print("SELECTION_OK word_and_translate")

        state.close()
        reader.setSelectedRange(NSRange(location: range.location, length: 0))
        reader.setSelectedRange(range)
        await state.waitForCard()
        precondition(state.model?.text == snake && state.selected == snake)
        state.close()
        reader.finishSelection(startedDrag: false)
        await state.waitForCard()
        precondition(state.model?.text == snake)
        print("SELECTION_OK reselect_after_close")

        state.choose(soft)
        precondition(reader.selectedRange().length == 0)
        reader.setSelectedRange(NSRange(location: range.location, length: 3), affinity: .downstream, stillSelecting: true)
        precondition(state.selected == soft && state.model == nil)
        reader.setSelectedRange(range, affinity: .downstream, stillSelecting: true)
        precondition(state.selected == soft)
        reader.setSelectedRange(range, affinity: .downstream, stillSelecting: false)
        await state.waitForCard()
        precondition(state.selected == snake && state.model?.text == snake)
        host.layoutSubtreeIfNeeded()
        precondition(reader.selectedRange() == range && reader.visibleRect.origin == origin)
        precondition(reader.firstRect(forCharacterRange: range, actualRange: nil) == rect)
        print("SELECTION_OK final_range_and_layout")

        state.choose(soft, lookup: true)
        reader.setSelectedRange((reader.string as NSString).range(of: "camelCase"))
        reader.setSelectedRange(range)
        state.open(dictionary: false)
        await state.waitForCard()
        await Task.yield()
        precondition(state.selected == snake && state.model?.text == snake && state.model?.showsDictionary == false)
        let translation = state.model
        reader.selectionDidSettle()
        await state.waitForCard()
        precondition(state.model === translation)
        print("SELECTION_OK latest_wins")

        reader.setSelectedRange(NSRange(location: range.location - 1, length: 1))
        precondition(state.selected.isEmpty && state.model == nil)
        state.open(dictionary: false)
        await state.waitForCard()
        precondition(state.model == nil)
        reader.setSelectedRange(range)
        await state.waitForCard()
        precondition(state.selected == snake && state.model?.text == snake)
        print("SELECTION_OK newline_then_recovery")

        let current = state.model
        state.selectParagraphForDrag()
        reader.finishSelection(startedDrag: true)
        reader.selectionDidSettle()
        await Task.yield()
        precondition(reader.selectedRange().length == LabState.paragraph.utf16.count)
        precondition(state.model === current && state.selected == snake)
        print("SELECTION_OK drag_preparation")
    }

    static func verifyInstalled(host: NSView, state: LabState) async -> Bool {
        guard let reader = state.reader, state.live else { return false }
        func result(_ expected: String) async -> String? {
            await state.waitForCard()
            guard let model = state.model, model.text == expected, model.targetCode == "zh-Hans" else { return nil }
            if model.sourceCode != "en" {
                print("SELECTION_SOURCE_OVERRIDE", model.sourceCode ?? "auto")
                model.switchSource(to: "en")
            }
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if model.phase != .checking && model.phase != .translating { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return model.translatedText
        }
        state.choose(soft)
        state.open(dictionary: false)
        guard let old = await result(soft) else {
            print("SELECTION_NOT_VERIFIED previous")
            return false
        }
        let range = word(in: reader)
        reader.setSelectedRange(range)
        await state.waitForCard()
        guard state.selected == snake, state.model?.text == snake else {
            print("SELECTION_NOT_VERIFIED selection")
            return false
        }
        state.open(dictionary: false)
        guard let translated = await result(snake), translated != old, state.model?.input == "snake case",
              reader.selectedRange() == range else {
            print("SELECTION_NOT_VERIFIED translation")
            return false
        }
        print("SELECTION_INSTALLED_OK", old, snake, translated)
        try? await Task.sleep(for: .milliseconds(200))
        return true
    }
}
