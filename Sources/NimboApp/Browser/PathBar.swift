import SwiftUI

/// Clickable breadcrumb. Click a segment to navigate; the pencil switches to a text field to type a path.
struct PathBar: View {
    let model: BrowserModel
    @StateObject private var editingBox = Box(false)
    @StateObject private var textBox = Box("")
    @FocusState private var fieldFocused: Bool

    private struct Segment: Identifiable {
        let id: String   // full path
        let title: String
        let isRoot: Bool
    }

    private var segments: [Segment] {
        var out = [Segment(id: "/", title: "/", isRoot: true)]
        var acc = ""
        for comp in model.path.split(separator: "/", omittingEmptySubsequences: true) {
            acc += "/" + comp
            out.append(Segment(id: acc, title: String(comp), isRoot: false))
        }
        return out
    }

    var body: some View {
        HStack(spacing: 4) {
            if editingBox.value {
                TextField(bs("browser.path.placeholder", "Ruta"), text: $textBox.value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .focused($fieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { editingBox.value = false }
            } else {
                crumbs
            }
            Button {
                if editingBox.value { editingBox.value = false } else {
                    textBox.value = model.path
                    editingBox.value = true
                    fieldFocused = true
                }
            } label: {
                Image(systemName: editingBox.value ? "xmark.circle.fill" : "character.cursor.ibeam")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(bs("browser.path.edit", "Escribir una ruta"))
            .accessibilityLabel(bs("browser.path.edit", "Escribir una ruta"))
        }
    }

    private var crumbs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, seg in
                        if index > 1 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        let isLast = index == segments.count - 1
                        Button { model.navigate(to: seg.id) } label: {
                            Group {
                                if seg.isRoot {
                                    Image(systemName: model.side == .local ? "internaldrive" : "server.rack")
                                } else {
                                    Text(verbatim: seg.title).lineLimit(1)
                                }
                            }
                            .font(.callout.weight(isLast ? .semibold : .regular))
                            .foregroundStyle(isLast ? Color.primary : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLast)
                        .id(seg.id)
                        .accessibilityLabel(seg.isRoot ? bs("browser.path.root", "Raíz") : seg.title)
                    }
                }
            }
            .onChange(of: model.path) { _, new in withAnimation { proxy.scrollTo(new, anchor: .trailing) } }
            .onAppear { proxy.scrollTo(model.path, anchor: .trailing) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commit() {
        editingBox.value = false
        let typed = textBox.value.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        let target = typed.hasPrefix("~") ? (typed as NSString).expandingTildeInPath : typed
        model.navigate(to: target.hasPrefix("/") ? target : model.childPath(target))
    }
}
