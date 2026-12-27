import AppKit
import UniformTypeIdentifiers

/// 在未显示的窗口内调用已注册的拖放目的地。只使用独立临时板，不注入输入事件。
@MainActor
enum LabDropChecks {
    static func verify(host: NSView, state: LabState) async {
        func views(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { views($0) }
        }

        let paragraph = LabState.paragraph
        let source = views(host).compactMap { $0 as? SampleReader }.first!
        state.selectParagraphForDrag()
        let text = (source.string as NSString).substring(with: source.selectedRange())
        precondition(text == paragraph)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        enum Scenario: CaseIterable {
            case empty, dictionary, translation, comparison, margin, longText, longCompare
            case blank, oversize, newerSelection, close, newerDrop, switchService
        }
        for (index, scenario) in Scenario.allCases.enumerated() {
            let long = scenario == .longText || scenario == .longCompare
            state.choose(long ? String(repeating: "Example paragraph. ", count: 48) : "snake_case")
            if scenario != .empty {
                state.open(dictionary: scenario == .dictionary)
                await state.waitForCard()
                guard let card = state.model else { fatalError("missing previous card") }
                card.start()
                if scenario == .comparison || scenario == .longCompare { card.switchMode(to: .compare) }
                await card.waitUntilFinished()
            }
            try? await Task.sleep(for: .milliseconds(130))
            host.layoutSubtreeIfNeeded()
            let oldCard = state.model
            state.selectParagraphForDrag()
            precondition(state.model === oldCard && source.selectedRange().length == paragraph.utf16.count)
            let previous = state.selected
            let point: NSPoint
            if long {
                let inner = views(host).compactMap { $0 as? NSTextView }.first { $0 !== source && $0.string.count > 250 }
                guard let inner else { fatalError("missing scrollable result") }
                point = inner.convert(CGPoint(x: 40, y: 10), to: nil)
            } else {
                point = CGPoint(x: host.bounds.width * 0.75, y: scenario == .margin ? 45 : host.bounds.height - 180)
            }
            let content = scenario == .blank ? "  " : scenario == .oversize ? String(repeating: "z", count: 8193) : text
            board.clearContents()
            precondition(board.setString(content, forType: .string))
            guard let destination = views(host).first(where: {
                !$0.registeredDraggedTypes.isEmpty && $0.bounds.contains($0.convert(point, from: nil))
            }) else { fatalError("missing drop destination") }
            let drag = SampleDrag(source, board, point, index + 1)
            precondition(!destination.draggingEntered(drag).isEmpty)
            precondition(!destination.draggingUpdated(drag).isEmpty)
            precondition(destination.prepareForDragOperation(drag))
            precondition(destination.performDragOperation(drag))
            switch scenario {
            case .newerSelection: state.choose("getUserName", lookup: true)
            case .close: state.close()
            case .newerDrop: precondition(state.receiveDrop([NSItemProvider(object: "“getUserName,”" as NSString)]))
            case .switchService: state.live = true
            default: break
            }
            await state.waitForCard()
            // 允许旧回调到达，以发现对后续选择的覆盖。
            try? await Task.sleep(for: .milliseconds(180))
            for _ in 0..<100 where state.dropID != nil { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(state.dropID == nil, "pending drop")
            switch scenario {
            case .blank, .oversize:
                precondition(state.model === oldCard && state.selected == previous && state.note.contains("已保留原内容"))
            case .newerSelection:
                precondition(state.model?.text == "getUserName" && state.selected == "getUserName")
            case .close, .switchService:
                precondition(state.model == nil && state.selected == previous && !state.receivedDrop)
                if state.live { state.live = false }
            case .newerDrop:
                precondition(state.selected == "“getUserName,”" && state.receivedDrop)
            default:
                precondition(state.selected == paragraph && state.model == nil && state.receivedDrop)
            }
            print("DROP_OK", scenario)
        }

        state.choose("getUserName", lookup: true)
        await state.waitForCard()
        let previous = state.model
        let item = NSItemProvider(object: "example" as NSString)
        precondition(!state.receiveDrop([]))
        precondition(!state.receiveDrop([item, item]))
        let file = NSItemProvider()
        file.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { _ in
            fatalError("file representation must never load")
        }
        precondition(!state.receiveDrop([file]))
        precondition(state.model === previous)
        print("DROP_OK empty_multiple_file")
        let broken = NSItemProvider()
        broken.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { complete in
            complete(nil, CocoaError(.fileReadCorruptFile))
            return nil
        }
        precondition(state.receiveDrop([broken]))
        for _ in 0..<100 where state.dropID != nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(state.dropID == nil && state.model === previous && state.note.contains("无法读取"))
        print("DROP_OK decode_failure")
        let delayed = NSItemProvider()
        delayed.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { complete in
            DispatchQueue.global().asyncAfter(deadline: .now() + 5.25) {
                complete(Data("late".utf8), nil)
            }
            return nil
        }
        precondition(state.receiveDrop([delayed]))
        try? await Task.sleep(for: .milliseconds(5650))
        precondition(state.dropID == nil && state.note.contains("超时") && state.model === previous && state.selected == "getUserName")
        print("DROP_OK timeout_late_completion")
        state.selectParagraphForDrag()
        precondition(state.receiveDrop([NSItemProvider(object: text as NSString)]))
        for _ in 0..<100 where state.dropID != nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(state.receivedDrop && state.selected == text && state.model == nil)
        print("DROP_OK retry_after_timeout")
        source.setSelectedRange(NSRange(location: 0, length: 0))
    }
}

@MainActor
private final class SampleDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    let draggingSource: Any?
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingSequenceNumber: Int
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    init(_ source: NSTextView, _ board: NSPasteboard, _ point: NSPoint, _ sequence: Int) {
        draggingDestinationWindow = source.window
        draggingSource = source
        draggingPasteboard = board
        draggingLocation = point
        draggingSequenceNumber = sequence
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                      classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                      using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        let objects = draggingPasteboard.readObjects(forClasses: classes, options: searchOptions) ?? []
        var stop = ObjCBool(false)
        for (index, object) in objects.enumerated() {
            if let value = object as? NSPasteboardWriting {
                block(NSDraggingItem(pasteboardWriter: value), index, &stop)
                if stop.boolValue { break }
            }
        }
    }
}
