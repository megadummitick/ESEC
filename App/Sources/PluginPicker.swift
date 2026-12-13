import SwiftUI

/// Pick a plugin to add (or to replace one in the chain). Favorites first, then everything by maker.
struct PluginPicker: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let mode: PickerMode

    @State private var search = ""
    @State private var selection: String?
    @FocusState private var searchFocused: Bool

    private var filtered: [PluginInfo] {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return model.plugins }
        return model.plugins.filter { p in
            let text = "\(p.name) \(p.maker) \(p.category)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private var favorites: [PluginInfo] {
        filtered.filter(\.favorite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var byMaker: [(maker: String, plugins: [PluginInfo])] {
        Dictionary(grouping: filtered, by: \.maker)
            .map { (maker: $0.key, plugins: $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { $0.maker.localizedStandardCompare($1.maker) == .orderedAscending }
    }

    private var title: String {
        switch mode {
        case .add: return "Add Plugin"
        case .replace(let i): return "Replace Plugin \(i + 1)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 480, height: 580)
        .onAppear { searchFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold))
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search plugins or makers", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { if filtered.count == 1 { choose(filtered[0]) } }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if model.state.scan.running {
                ScanProgressRow(scan: model.state.scan)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        if model.plugins.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "puzzlepiece.extension").font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                Text(model.state.scan.running ? "Looking for your plugins…" : "No plugins found yet").font(.headline)
                if !model.state.scan.running {
                    Button("Scan for Plugins") { model.scan() }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if filtered.isEmpty {
            VStack { Spacer(); Text("No plugins match “\(search)”").foregroundStyle(.secondary); Spacer() }
                .frame(maxWidth: .infinity)
        } else {
            List(selection: $selection) {
                if !favorites.isEmpty {
                    Section("Favorites") {
                        ForEach(favorites) { row($0, showMaker: true) }
                    }
                }
                ForEach(byMaker, id: \.maker) { group in
                    Section(group.maker) {
                        ForEach(group.plugins) { row($0, showMaker: false) }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ plugin: PluginInfo, showMaker: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                model.setFavorite(plugin, !plugin.favorite)
            } label: {
                Image(systemName: plugin.favorite ? "star.fill" : "star")
                    .foregroundStyle(plugin.favorite ? Color.yellow : Color.secondary.opacity(0.6))
            }
            .buttonStyle(.borderless)
            .help(plugin.favorite ? "Remove from Favorites" : "Add to Favorites")

            VStack(alignment: .leading, spacing: 1) {
                Text(plugin.name)
                if showMaker {
                    Text(plugin.maker).font(.caption).foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text(plugin.format)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.tertiary))
        }
        .contentShape(Rectangle())
        .tag(plugin.id)
        .onTapGesture(count: 2) { choose(plugin) }
        .simultaneousGesture(TapGesture().onEnded { selection = plugin.id })
    }

    private var footer: some View {
        HStack {
            Text("\(model.plugins.count) plugins · Double-click to add")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(modeButtonTitle) {
                if let id = selection, let plugin = model.plugins.first(where: { $0.id == id }) { choose(plugin) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selection == nil)
        }
        .padding(16)
    }

    private var modeButtonTitle: String {
        if case .replace = mode { return "Replace" }
        return "Add"
    }

    private func choose(_ plugin: PluginInfo) {
        switch mode {
        case .add(let index): model.addPlugin(plugin, at: index)
        case .replace(let index): model.replacePlugin(at: index, with: plugin)
        }
        dismiss()
    }
}

struct ScanProgressRow: View {
    let scan: ScanState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: scan.progress)
            Text(scan.current.isEmpty ? "Looking for plugins…" : "Checking \(scan.current)…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
