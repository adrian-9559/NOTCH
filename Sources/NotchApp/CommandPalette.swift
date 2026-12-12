#if os(macOS)
import AppKit
import SwiftUI

struct CommandItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let section: String
    let keywords: [String]
    let action: () -> Void
}

final class CommandPaletteStore: ObservableObject {
    @Published var isOpen = false
    @Published var query = ""
    @Published var selection = 0

    func open() {
        query = ""
        selection = 0
        isOpen = true
    }

    func close() {
        isOpen = false
        query = ""
        selection = 0
    }

    func toggle() { isOpen ? close() : open() }

    func filtered(_ items: [CommandItem]) -> [CommandItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { item in
            if item.title.lowercased().contains(q) { return true }
            if item.subtitle.lowercased().contains(q) { return true }
            return item.keywords.contains { $0.lowercased().contains(q) }
        }
    }

    func moveSelection(by delta: Int, count: Int) {
        guard count > 0 else { selection = 0; return }
        selection = max(0, min(count - 1, selection + delta))
    }

    func runSelected(_ items: [CommandItem]) {
        // Guardia de doble disparo: la paleta escucha Enter por dos
        // caminos (onSubmit del campo y onKeyPress del contenedor) y
        // sin esto el segundo ejecutaba items[0] tras cerrar.
        guard isOpen else { return }
        let f = filtered(items)
        guard f.indices.contains(selection) else { return }
        let action = f[selection].action
        close()
        DispatchQueue.main.async { action() }
    }
}

struct CommandPaletteView: View {
    @ObservedObject var store: CommandPaletteStore
    let items: [CommandItem]
    @ObservedObject private var settings = NotchSettings.shared
    @FocusState private var focused: Bool

    private var filtered: [CommandItem] { store.filtered(items) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(settings.accent)
                TextField(tr("cmd.search"), text: $store.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { store.runSelected(items) }
                if !store.query.isEmpty {
                    Button {
                        store.query = ""
                        store.selection = 0
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }
                Text("esc")
                    .font(.notchMono(9))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            Divider().background(Color.white.opacity(0.1))

            if filtered.isEmpty {
                Text(tr("cmd.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                commandRow(item, index: idx)
                                    .id(item.id)
                                    .onTapGesture {
                                        store.selection = idx
                                        store.runSelected(items)
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 280)
                    .onChange(of: store.selection) { _, newVal in
                        let f = filtered
                        if f.indices.contains(newVal) {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(f[newVal].id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 520)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
        .onAppear {
            focused = true
            store.selection = 0
        }
        .onChange(of: store.query) { _, _ in store.selection = 0 }
        .onKeyPress(.upArrow) { store.moveSelection(by: -1, count: filtered.count); return .handled }
        .onKeyPress(.downArrow) { store.moveSelection(by: 1, count: filtered.count); return .handled }
        .onKeyPress(.escape) { store.close(); return .handled }
        .onKeyPress(.return) { store.runSelected(items); return .handled }
    }

    private func commandRow(_ item: CommandItem, index: Int) -> some View {
        let selected = index == store.selection
        return HStack(spacing: 10) {
            Image(systemName: item.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? settings.accent : Color.white.opacity(0.55))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? settings.accent.opacity(0.18) : Color.white.opacity(0.06))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
            Spacer()
            if selected {
                Text("↩")
                    .font(.notchMono(10))
                    .foregroundStyle(Color.white.opacity(0.35))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? settings.accent.opacity(0.16) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { h in if h { store.selection = index } }
    }
}
#endif
