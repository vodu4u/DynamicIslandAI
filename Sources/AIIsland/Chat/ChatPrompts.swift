import AppKit
import SwiftUI

/// Buttons of the decision cards.
struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View { Pill(prominent: prominent, configuration: configuration) }

    private struct Pill: View {
        let prominent: Bool
        let configuration: ButtonStyleConfiguration
        @ViewState private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let lit = hovering && enabled
            configuration.label
                .font(.system(size: ChatTheme.s(12), weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .foregroundStyle(prominent ? Color.inkInverse : Color.ink)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.ink.opacity(prominent ? (configuration.isPressed ? 0.7 : lit ? 1 : 0.88)
                                              : (configuration.isPressed ? 0.2 : lit ? 0.14 : 0.08))))
                .opacity(enabled ? 1 : 0.4)
                .onPointerHover(clickable: enabled) { hovering = $0 }
        }
    }
}

/// As tall as its content, up to a limit; scrolls beyond it.
private struct CappedScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: Content
    @ViewState private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            // Whole points only: a scroller coming and going must not set off another layout.
            content.onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - height) >= 1 { height = $0 } }
        }
        .frame(height: min(height, limit))
        .scrollDisabled(height <= limit)
    }
}

/// Codex is waiting for a decision: approve a command, an edit, an MCP tool, or answer a question.
/// Sits right above the message box, so it's always in view.
struct ApprovalCard: View {
    let approval: ChatApproval
    let more: Int
    let model: IslandViewModel
    let decide: (ChatAnswer, [String: String]) -> Void
    @ViewState private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !isQuestion {
                HStack(spacing: 7) {
                    Image(systemName: symbol).foregroundStyle(.orange)
                    Text(approval.title)
                    Spacer()
                    if more > 0 { Text("+\(more) more").font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary) }
                }
                .font(.system(size: ChatTheme.s(13), weight: .medium))
            }
            if !approval.detail.isEmpty {
                CappedScroll(limit: 150) { detail }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.surface(0.075)))
            }
            if !approval.fields.isEmpty {
                CappedScroll(limit: isQuestion ? 420 : 260) {
                    VStack(alignment: .leading, spacing: isQuestion ? 16 : 9) {
                        ForEach(approval.fields) { field in
                            FieldRow(field: field, model: model, value: binding(field), question: isQuestion,
                                     // One question with one answer: picking it sends it.
                                     submit: oneTap ? { v in values[field.id] = v; decide(.allow, values) } : nil)
                        }
                    }
                }
            }
            if approval.unsupported {
                Text("AI Island can't show this form. Answer it in the Codex app, or decline.").font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary)
            }
            HStack(spacing: 7) {
                if isQuestion, more > 0 { Text("+\(more) more").font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary) }
                if let url = approval.url {
                    Button("Open \(url.host ?? "page")") { LinkOpener.leave(for: url) }.buttonStyle(PillButtonStyle()).help(url.absoluteString)
                }
                Spacer()
                Button(approval.remote ? "Hide" : approval.kind == .question ? "Skip" : "Decline") { decide(.decline, values) }
                    .buttonStyle(PillButtonStyle())
                    .help(approval.remote ? "Hide it here; it stays open in the Claude app" : "")
                if approval.canRemember, !approval.unsupported, approval.fields.isEmpty {
                    Button("Allow for this chat") { decide(.allowForChat, values) }.buttonStyle(PillButtonStyle())
                }
                if !approval.unsupported, !oneTap || typedOther {
                    Button(acceptTitle) { decide(.allow, values) }.buttonStyle(PillButtonStyle(prominent: true))
                        .disabled(!approval.isComplete(values))
                }
            }
        }
        .padding(isQuestion ? 14 : 12)
        .background(RoundedRectangle(cornerRadius: isQuestion ? 16 : 14, style: .continuous).fill(Color.surface(0.15)))
        .overlay(RoundedRectangle(cornerRadius: isQuestion ? 16 : 14, style: .continuous)
            .stroke(isQuestion ? Color.ink.opacity(0.1) : Color.orange.opacity(0.4)))
        .frame(maxWidth: ChatTheme.column + 20)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14).padding(.top, 4)
    }

    private var detail: some View {
        Text(approval.detail).font(.system(size: ChatTheme.s(12), design: approval.kind == .mcp ? .default : .monospaced))
            .textSelection(.enabled).padding(9).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isQuestion: Bool { approval.kind == .question }
    /// A single single-answer question: the options send themselves (no Send button unless you type your own).
    private var oneTap: Bool {
        isQuestion && approval.fields.count == 1 && approval.fields[0].kind == .choice && !approval.fields[0].multiple
    }
    private var typedOther: Bool {
        guard let f = approval.fields.first, let v = values[f.id] else { return false }
        return !v.isEmpty && !f.options.contains { $0.value == v }
    }

    private var acceptTitle: String {
        if approval.kind == .question { return "Send" }
        return approval.url != nil ? "Done" : approval.fields.isEmpty ? "Allow" : "Submit"
    }

    private var symbol: String {
        switch approval.kind {
        case .command: "terminal"
        case .fileChange: "doc.text"
        case .permissions: "lock.open"
        case .mcp: "puzzlepiece.extension"
        case .question: "questionmark.bubble"
        }
    }

    private func binding(_ f: ChatField) -> Binding<String> {
        Binding(get: { values[f.id] ?? f.initial }, set: { values[f.id] = $0 })
    }
}

private struct FieldRow: View {
    let field: ChatField
    let model: IslandViewModel
    @Binding var value: String
    /// Claude's question: lettered options, as in the Claude app.
    var question = false
    /// Picking an option sends the answer at once.
    var submit: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: question ? 8 : 5) {
            if field.kind != .toggle {
                Text(field.title).font(.system(size: ChatTheme.s(question ? 14 : 12.5))).fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(question ? 2 : 0)
                    .padding(.horizontal, question ? 4 : 0).padding(.bottom, question ? 2 : 0)
            }
            if question, field.kind == .choice {
                VStack(spacing: 2) {
                    ForEach(Array(field.options.enumerated()), id: \.element.value) { i, option in
                        let on = field.multiple ? picked.contains(option.value) : value == option.value
                        QuestionOption(letter: Self.letter(i), option: option, on: on, multiple: field.multiple, arrow: submit != nil) {
                            if let submit { submit(option.value) } else { pick(option.value) }
                        }
                    }
                    if field.allowsOther && !field.multiple {
                        OtherOption(text: Binding(get: { field.options.contains { $0.value == value } ? "" : value }, set: { value = $0 }),
                                    model: model) { if let submit, !value.isEmpty { submit(value) } }
                    }
                }
            } else {
                plain
            }
        }
    }

    private static func letter(_ i: Int) -> String { i < 26 ? String(UnicodeScalar(65 + i)!) : "\(i + 1)" }

    @ViewBuilder private var plain: some View {
        Group {
            switch field.kind {
            case .toggle:
                Toggle(field.title, isOn: Binding(get: { value == "true" }, set: { value = $0 ? "true" : "false" })).font(.system(size: ChatTheme.s(12.5)))
            case .choice:
                ForEach(field.options, id: \.value) { option in
                    let on = field.multiple ? picked.contains(option.value) : value == option.value
                    Button { pick(option.value) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: field.multiple ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                                .font(.system(size: ChatTheme.s(11)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.label).font(.system(size: ChatTheme.s(12.5)))
                                if !option.detail.isEmpty { Text(option.detail).font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(SoftButtonStyle(selected: on))
                }
                if field.allowsOther && !field.multiple {
                    text("Something else…", Binding(get: { field.options.contains { $0.value == value } ? "" : value }, set: { value = $0 }))
                }
            case .secret:
                SecureField("", text: $value).textFieldStyle(.plain).modifier(FieldBox(model: model))
            case .text, .number, .integer:
                text(field.detail, $value)
            }
        }
    }

    /// Several picked: their labels in the options' order, joined by ",".
    private var picked: [String] { value.split(separator: ",").map(String.init) }

    private func pick(_ option: String) {
        guard field.multiple else { value = option; return }
        var set = Set(picked)
        if set.contains(option) { set.remove(option) } else { set.insert(option) }
        value = field.options.map(\.value).filter(set.contains).joined(separator: ",")
    }

    private func text(_ placeholder: String, _ binding: Binding<String>) -> some View {
        TextField(placeholder, text: binding).textFieldStyle(.plain).font(.system(size: ChatTheme.s(12.5))).modifier(FieldBox(model: model))
    }

    private struct FieldBox: ViewModifier {
        let model: IslandViewModel
        func body(content: Content) -> some View {
            content.padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.surface(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.ink.opacity(0.14)))
                .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
        }
    }
}

/// Codex's plan for the running task; folds to its current step.
struct PlanCard: View {
    @Environment(\.chatAccent) private var accent
    let steps: [ChatPlanStep]
    @AppStorage("codexPlanOpen") private var open = true

    var body: some View {
        let done = steps.filter { $0.status == .completed }.count
        let current = steps.first { $0.status == .inProgress } ?? steps.first { $0.status == .pending }
        VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checklist").font(.system(size: ChatTheme.s(11)))
                    Text(open ? "Plan" : current?.text ?? "Plan").lineLimit(1)
                    Spacer(minLength: 6)
                    Text("\(done)/\(steps.count)").monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(8), weight: .semibold)).rotationEffect(.degrees(open ? 0 : -90))
                }
                .font(.system(size: ChatTheme.s(12)))
            }
            .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 8, vertical: 5))
            if open {
                CappedScroll(limit: 132) { list }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.surface(0.13)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.ink.opacity(0.07)))
        .frame(maxWidth: ChatTheme.column + 20)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14).padding(.top, 4)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: step.status == .completed ? "checkmark.circle.fill" : step.status == .inProgress ? "circle.dotted.circle" : "circle")
                        .font(.system(size: ChatTheme.s(11)))
                        .foregroundStyle(step.status == .inProgress ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
                    Text(step.text).font(.system(size: ChatTheme.s(12)))
                        .foregroundStyle(step.status == .inProgress ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 5)
    }
}

/// Project files matching "@…" in the message box.
struct MentionList: View {
    let files: [ChatFileMatch]
    let selection: Int
    let pick: (ChatFileMatch) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(files.enumerated()), id: \.element.id) { i, file in
                Button { pick(file) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: file.isFolder ? "folder" : "doc").font(.system(size: ChatTheme.s(10.5))).frame(width: 14)
                        Text(file.name).font(.system(size: ChatTheme.s(12.5))).lineLimit(1).layoutPriority(1)
                        Text(file.folder).font(.system(size: ChatTheme.s(11))).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(SoftButtonStyle(vertical: 5, selected: i == selection))
            }
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.surface(0.16)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.ink.opacity(0.13)))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    }
}

/// A small preview of an image file, decoded once.
struct FileThumbnail: View {
    let url: URL
    let size: CGFloat
    /// Keep the picture's shape (`size` is then its height; wide ones up to 2.6× as wide), not a square crop.
    var shaped = false
    @ViewState private var image: NSImage?
    @ViewState private var missing = false

    private var width: CGFloat {
        guard shaped, let image, image.size.height > 0 else { return size }
        return min(size * 2.6, max(size * 0.6, size * image.size.width / image.size.height))
    }

    var body: some View {
        ZStack {
            Color.ink.opacity(0.06)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else if missing { Image(systemName: "photo").foregroundStyle(.tertiary) }
        }
        .frame(width: width, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            let pixels = size * (shaped ? 6 : 2.5)
            let key = "\(url.path)|\(pixels)" as NSString
            if let known = Self.decoded.object(forKey: key) { image = known; return }
            let cg = await Task.detached(priority: .utility) { Self.decode(url, pixels) }.value
            if let cg {
                let picture = NSImage(cgImage: cg, size: .zero)
                Self.decoded.setObject(picture, forKey: key)
                image = picture
            } else { missing = true }
        }
    }

    /// Decoded once per picture and size: opening a chat again shows them at once.
    private static let decoded: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 0
        c.countLimit = 400
        return c
    }()

    private nonisolated static func decode(_ url: URL, _ pixels: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }
}

/// One answer of Claude's question: a letter tile, the label (with a "Recommended" tag when Claude marked it so),
/// its explanation, and an arrow when picking it sends.
private struct QuestionOption: View {
    let letter: String
    let option: ChatField.Option
    let on: Bool
    let multiple: Bool
    let arrow: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    /// "Plan A (Recommended)" → ("Plan A", true).
    private var label: (String, Bool) {
        guard let r = option.label.range(of: #"\s*\(recommended\)\s*$"#, options: [.regularExpression, .caseInsensitive]) else { return (option.label, false) }
        return (String(option.label[..<r.lowerBound]), true)
    }

    var body: some View {
        let (title, recommended) = label
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if multiple && on { Image(systemName: "checkmark").font(.system(size: ChatTheme.s(11), weight: .bold)) }
                    else { Text(letter).font(.system(size: ChatTheme.s(12.5), weight: .medium)) }
                }
                .foregroundStyle(on ? Color.inkInverse : Color.ink.opacity(0.7))
                .frame(width: ChatTheme.s(26), height: ChatTheme.s(26))
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? Color.ink.opacity(0.85) : Color.ink.opacity(0.08)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: ChatTheme.s(13.5), weight: .medium)).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommended {
                            Text("Recommended").font(.system(size: ChatTheme.s(10.5), weight: .medium))
                                .foregroundStyle(Color.blue.opacity(0.95))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(Color.blue.opacity(0.16)))
                        }
                    }
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.system(size: ChatTheme.s(12))).foregroundStyle(.secondary)
                            .lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, ChatTheme.s(3))
                Spacer(minLength: 8)
                if arrow {
                    Image(systemName: "arrow.right").font(.system(size: ChatTheme.s(12), weight: .medium))
                        .foregroundStyle(Color.ink.opacity(hovering ? 0.8 : 0.4))
                        .frame(height: ChatTheme.s(26))
                        .offset(x: hovering ? 2 : 0)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.ink.opacity(on ? 0.1 : hovering ? 0.07 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { hovering = $0 }
    }
}

/// "Something else": your own answer, in the same row shape (Return sends it when picking sends).
private struct OtherOption: View {
    @Binding var text: String
    let model: IslandViewModel
    let send: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "pencil").font(.system(size: ChatTheme.s(12), weight: .medium))
                .foregroundStyle(Color.ink.opacity(0.7))
                .frame(width: ChatTheme.s(26), height: ChatTheme.s(26))
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(0.08)))
            TextField("", text: $text, prompt: Text("Something else").foregroundStyle(Color.ink.opacity(0.45)), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: ChatTheme.s(13.5)))
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit(send)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.ink.opacity(focused || !text.isEmpty ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { model.makeKey(); focused = true }
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
    }
}
