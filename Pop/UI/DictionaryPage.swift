import SwiftUI

/// 翻译页只预览首义，查词页按原词、词性、义项和例句展开。
struct DictionaryPreview: View {
    let lookup: DictionaryLookup
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "character.book.closed").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    if let match = lookup.whole {
                        if let sound = match.layout.pronunciation {
                            Text(sound).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(match.layout.preview.isEmpty ? match.summary : match.layout.preview).lineLimit(2)
                    } else {
                        Text("分词释义").font(.caption).foregroundStyle(.secondary)
                        Text(lookup.parts.map(\.query).joined(separator: "  ·  ")).lineLimit(2)
                    }
                }
                .font(.callout)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.primary)
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看完整释义（⌘D）")
    }
}

struct DictionaryPage: View {
    @ObservedObject var model: TranslationModel
    let onAction: (CardAction) -> Void
    let onMore: (() -> Void)?
    private var index: Int { model.partIndex }

    private func partPicker(_ entries: [DictionaryLookup.Entry]) -> some View {
        Picker("分词释义", selection: Binding(get: { index }, set: model.selectPart)) {
            ForEach(entries.indices, id: \.self) { i in Text(entries[i].query).tag(i) }
        }
        .labelsHidden()
    }

    var body: some View {
        if let lookup = model.lookup {
            let entries = lookup.entries
            let entry = entries.indices.contains(index) ? entries[index] : nil
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(lookup.term)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .lineLimit(2).minimumScaleFactor(0.78).textSelection(.enabled).help(lookup.term)
                    Spacer(minLength: 2)
                    Button {
                        Speaker.shared.speak(model.selection?.expanded ?? lookup.term, language: model.sourceCode)
                    } label: {
                        Image(systemName: "speaker.wave.2").frame(width: 24, height: 24)
                    }
                    .buttonStyle(LookupIconStyle())
                    .accessibilityLabel(Text("朗读原文")).help("朗读原文")
                }
                if let expanded = model.selection?.expanded, model.selection?.isIdentifier == true,
                   lookup.whole == nil, entries.count != model.selection?.components.count {
                    Text(expanded).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        .textSelection(.enabled).help(expanded)
                }
            }
            if lookup.whole == nil && !entries.isEmpty {
                HStack(spacing: 6) {
                    Text("分词释义").font(.caption).foregroundStyle(.secondary)
                    if entries.count == 1 {
                        Text(entries[0].query).font(.body.weight(.medium)).foregroundStyle(.tint)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            partPicker(entries).pickerStyle(.segmented).fixedSize()
                            partPicker(entries).pickerStyle(.menu)
                        }
                    }
                }
                .help("未找到完整词条，选择其中一个词查看释义")
            }
            if let entry {
                HStack(spacing: 8) {
                    if let head = entry.layout.headword, head != lookup.term,
                       lookup.whole != nil || head.caseInsensitiveCompare(entry.query) != .orderedSame {
                        Text(head).font(.body.weight(.medium)).foregroundStyle(.tint).lineLimit(2).help(head)
                    } else if lookup.whole != nil && entry.query != lookup.term {
                        Text(entry.query).font(.body.weight(.medium)).foregroundStyle(.tint)
                    }
                    if let sound = entry.layout.pronunciation {
                        Text(sound).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(sound)
                    }
                    if entry.layout.canHideExamples {
                        Spacer(minLength: 0)
                        Toggle("例句", isOn: $model.showExamples)
                            .toggleStyle(.switch).controlSize(.small).fixedSize()
                            .help("显示或隐藏例句（⌘E）")
                    }
                }
                Divider()
                DefinitionText(lines: entry.layout.displayedLines(showExamples: model.showExamples),
                               truncated: entry.layout.truncated)
                    .id(index)
                Divider()
            } else {
                Text(lookup.plainText)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.allowsTranslation {
                    Button("翻译所选文字") { model.showDictionary(false) }
                        .buttonStyle(.bordered)
                }
            }
            FlowLayout(spacing: 8) {
                if let entry {
                    Button("复制释义") { onAction(.copy(entry.definition)) }
                    if VocabularyStore.isWordLike(entry.query) {
                        Button("加入生词本") {
                            onAction(.addToVocabulary(word: lookup.whole == nil ? entry.query : lookup.term,
                                                      translation: entry.summary, source: model.sourceCode, target: nil))
                        }
                        .help(entry.query)
                    }
                }
                if let url = DictionaryLookup.url(for: entry?.query ?? lookup.term) {
                    Button { onAction(.open(url)) } label: {
                        Image(systemName: "book").accessibilityLabel(Text("在词典中打开"))
                    }
                    .buttonStyle(LookupIconStyle())
                    .help("在词典中打开")
                }
                if let onMore {
                    Button(action: onMore) {
                        Image(systemName: "ellipsis").accessibilityLabel(Text("更多功能"))
                    }
                    .buttonStyle(LookupIconStyle())
                    .help("更多功能")
                }
            }
            .controlSize(.small)
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text(model.savedWord).lineLimit(2)
            }
        }
    }
}

/// 统一辅助动作的点击区域，避免图标高度随符号变化。
struct LookupIconStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 26, height: 24)
            .background(.primary.opacity(configuration.isPressed ? 0.21 : hovering ? 0.13 : 0.07),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct DefinitionText: View {
    let lines: [DictionaryLayout.Line]
    let truncated: Bool

    var body: some View {
        ViewThatFits(in: .vertical) {
            if !truncated && lines.count <= 10 && lines.allSatisfy({ $0.text.utf8.count <= 900 }) {
                VStack(alignment: .leading, spacing: 7) { rows }.fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) { rows }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
            }
            .frame(height: 246)
        }
        .frame(maxWidth: .infinity, maxHeight: 246, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    @ViewBuilder private var rows: some View {
        ForEach(lines.indices, id: \.self) { i in
            let line = lines[i]
            if line.kind == .example {
                Text(line.text.dropFirst().trimmingCharacters(in: .whitespaces))
                    .font(.callout).foregroundStyle(.secondary).lineSpacing(2)
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1).fill(.secondary.opacity(0.35)).frame(width: 2)
                    }
                    .padding(.leading, 12)
            } else if let label = line.label {
                let rest = line.text.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
                if label.first?.isLetter == true {
                    VStack(alignment: .leading, spacing: 5) {
                        heading(label)
                        if !rest.isEmpty {
                            Text(rest).font(line.kind == .heading ? .callout : .body).lineSpacing(3)
                                .foregroundStyle(line.kind == .heading ? .secondary : .primary)
                        }
                    }
                    .padding(.top, i == 0 ? 0 : 5)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(label).font(.body.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 15, alignment: .trailing)
                        Text(rest).lineSpacing(3)
                    }
                    .padding(.top, i == 0 || lines[i - 1].kind == .heading ? 0 : 3)
                }
            } else if line.kind == .heading {
                heading(line.text).padding(.top, i == 0 ? 0 : 5)
            } else {
                Text(line.text).font(.body).lineSpacing(3)
            }
        }
        if truncated {
            Text("长词条仅显示部分内容，复制或在词典中打开可查看全文。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
    }
}
