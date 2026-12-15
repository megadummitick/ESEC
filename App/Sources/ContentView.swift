import SwiftUI

enum PickerMode: Identifiable {
    case add(at: Int)
    case replace(at: Int)
    var id: String {
        switch self {
        case .add(let i): return "add\(i)"
        case .replace(let i): return "replace\(i)"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var picker: PickerMode?
    @State private var showingSaveAs = false
    @State private var chainToDelete: String?

    private var slots: [SlotState] { model.state.slots }

    var body: some View {
        Form {
            banners
            inputSection
            chainSection
            headphonesSection
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                MuteButton()
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .background(.bar)
        }
        .frame(minWidth: 500, minHeight: 680)
        .toolbar { toolbar }
        .sheet(item: $picker) { mode in
            PluginPicker(mode: mode).environmentObject(model)
        }
        .sheet(isPresented: $showingSaveAs) {
            SaveChainSheet(initialName: model.state.chainName) { model.saveChain(as: $0) }
        }
        .confirmationDialog("Delete the chain “\(chainToDelete ?? "")”?",
                            isPresented: Binding(get: { chainToDelete != nil }, set: { if !$0 { chainToDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let name = chainToDelete { model.deleteChain(name) }
            }
        } message: {
            Text("It goes to the Trash, so you can still get it back from there.")
        }
        .background(WindowVisibilityReader { model.meters.isVisible = $0 })
        .focusedSceneValue(\.chainActions, ChainActions(addPlugin: addPlugin, save: save, saveAs: { showingSaveAs = true }))
    }

    // MARK: Sections

    @ViewBuilder private var banners: some View {
        UpdateBanner()
        if model.micDenied {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "mic.slash.fill").font(.title2).foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microphone access is off").font(.headline)
                        Text("macOS keeps the inputs silent until you allow it. Restart the app afterwards.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Settings") { model.openMicrophoneSettings() }
                }
                .padding(.vertical, 4)
            }
        }
        if !model.state.error.isEmpty {
            Section {
                Label(model.state.error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var inputSection: some View {
        Section {
            Picker("Channels", selection: Binding(get: { model.state.stereoInput }, set: { model.setStereoInput($0) })) {
                Text("Mono").tag(false)
                Text("Stereo").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(model.state.inputs.count < 2)
            .help("Mono: one input (a microphone) on both sides. Stereo: two inputs, one left and one right (a keyboard's L/R outputs).")

            if model.state.stereoInput {
                inputPicker("Left", selection: Binding(get: { model.state.inputChannel }, set: { model.setInput($0) }))
                inputPicker("Right", selection: Binding(get: { model.state.inputRight }, set: { model.setInputRight($0) }))
            } else {
                inputPicker("Microphone", selection: Binding(get: { model.state.inputChannel }, set: { model.setInput($0) }))
            }

            LabeledContent("Level") {
                InputMeter(meters: model.meters)
            }
        } header: {
            Text("Input")
        } footer: {
            if model.state.stereoInput && model.state.inputChannel == model.state.inputRight {
                Text("Left and Right are the same input, so it sounds like mono.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func inputPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Array(model.state.inputs.enumerated()), id: \.offset) { i, name in
                Text(name.isEmpty ? "Input \(i + 1)" : name).tag(i)
            }
        }
        .disabled(model.state.inputs.isEmpty)
    }

    private var chainSection: some View {
        Section {
            if slots.isEmpty {
                EmptyChainRow(add: addPlugin)
            } else {
                ChainList(slots: slots, replace: { picker = .replace(at: $0) })

                Button(action: addPlugin) {
                    Label("Add Plugin", systemImage: "plus.circle.fill")
                        .foregroundStyle(model.chainIsFull ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.borderless)
                .disabled(model.chainIsFull)
                .help(model.chainIsFull ? "A chain holds up to \(model.state.maxSlots) plugins" : "Add a plugin to the end of the chain")
            }
        } header: {
            HStack {
                Text("Plugin Chain")
                Spacer()
                if !slots.isEmpty {
                    Text("\(slots.count) of \(model.state.maxSlots)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } footer: {
            if !slots.isEmpty {
                Text(slots.count > 1
                     ? "Click a plugin to open it. Drag plugins to change the order: the voice goes through them from top to bottom."
                     : "Click a plugin to open it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var headphonesSection: some View {
        Section("Headphones") {
            Picker("Output", selection: Binding(get: { model.state.outputLeft }, set: { model.setOutput($0) })) {
                ForEach(model.state.outputs, id: \.left) { pair in
                    Text("Outputs \(pair.left + 1)–\(pair.left + 2)  ·  \(pair.names)").tag(pair.left)
                }
            }
            .disabled(model.state.outputs.isEmpty)

            LabeledContent("Volume") {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary).font(.caption)
                    Slider(value: Binding(get: { model.state.gainDb }, set: { model.setGain(($0 * 2).rounded() / 2) }),
                           in: -40...12)
                        .frame(minWidth: 140)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).font(.caption)
                    Text(gainText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .trailing)
                        .onTapGesture(count: 2) { model.setGain(0) }
                        .help("Double-click for 0 dB")
                }
            }

            LabeledContent("Level") {
                OutputMeter(meters: model.meters)
            }
        }
    }

    private var gainText: String {
        let db = model.state.gainDb
        return db == 0 ? "0 dB" : String(format: "%+.1f dB", db)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ChainMenu(saveAs: { showingSaveAs = true }, delete: { chainToDelete = $0 }, save: save)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            StatusPill(meters: model.meters)
            SettingsButton()
        }
    }

    // MARK: Actions

    private func addPlugin() {
        guard !model.chainIsFull else { return }
        picker = .add(at: slots.count)
    }

    private func save() {
        if model.state.chainName.isEmpty { showingSaveAs = true }
        else { model.saveChain(as: model.state.chainName) }
    }
}

// MARK: - Chain rows

struct SlotRow: View {
    @EnvironmentObject private var model: AppModel
    let index: Int
    var number: Int? = nil       // the number to show; differs from index + 1 while another plugin is dragged past
    let slot: SlotState
    let count: Int
    let replace: () -> Void
    var lifted = false           // this row is being dragged
    var dragActive = false       // some row is being dragged

    @State private var hovering = false

    private var failed: Bool { !slot.error.isEmpty }
    private var active: Bool { !slot.bypassed }
    private var canOpen: Bool { !failed && !slot.loading }

    var body: some View {
        HStack(spacing: 12) {
            SlotBadge(number: number ?? index + 1, active: active && !failed)

            VStack(alignment: .leading, spacing: 2) {
                Text(slot.name)
                    .fontWeight(.medium)
                    .foregroundStyle(active ? .primary : .secondary)
                    .lineLimit(1)
                subtitle
                    .font(.caption)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if slot.loading {
                ProgressView().controlSize(.small)
            } else if !failed {
                Toggle("Active", isOn: Binding(get: { active }, set: { model.setActive($0, at: index) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .help(active ? "Bypass this plugin" : "Turn this plugin back on")
            }

            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .padding(.vertical, 2)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(lifted ? Color(nsColor: .controlBackgroundColor)
                             : Color.primary.opacity(hovering && canOpen && !dragActive ? 0.06 : 0))
                .shadow(color: .black.opacity(lifted ? 0.28 : 0), radius: 10, y: 4)
                .padding(.horizontal, -8)
                .padding(.vertical, 1)
        )
        .scaleEffect(lifted ? 1.02 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(canOpen && !dragActive ? "Click to open \(slot.name). Drag to move it." : "")
        .contextMenu { menuItems }
    }

    @ViewBuilder private var subtitle: some View {
        if failed {
            Text(slot.error).foregroundStyle(.red)
        } else if slot.loading {
            Text("Loading…").foregroundStyle(.secondary)
        } else {
            let latency = slot.latencyMs > 0.05 ? String(format: "  ·  +%.1f ms", slot.latencyMs) : ""
            Text("\(slot.maker)\(latency)\(slot.bypassed ? "  ·  Bypassed" : "")")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Open Plugin Window") { model.openEditor(at: index) }
            .disabled(!canOpen)
        Button("Replace…", action: replace)
        Divider()
        Button("Move Up") { model.moveSlots(from: [index], to: index - 1) }
            .disabled(index == 0)
        Button("Move Down") { model.moveSlots(from: [index], to: index + 2) }
            .disabled(index >= count - 1)
        Divider()
        Button("Remove", role: .destructive) { model.removeSlot(at: index) }
    }
}

/// A small coloured square with the slot number, like the icons in System Settings.
struct SlotBadge: View {
    let number: Int
    let active: Bool

    private static let colors: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .red]

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(active ? Self.colors[(number - 1) % Self.colors.count].gradient : Color.gray.opacity(0.35).gradient)
            .frame(width: 26, height: 26)
            .overlay(
                Text("\(number)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            )
    }
}

struct EmptyChainRow: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("No plugins yet").font(.headline)
            Text("Add Auto-Tune, a compressor, or whatever the artist needs to hear.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add Plugin…", action: add)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

// MARK: - Chain list with drag to reorder

/// The plugins, drawn as one block so a dragged row can move freely over the others: the row lifts and
/// follows the pointer, the rows it passes slide out of the way, and on release it settles into the gap.
/// The engine changes once, when the plugin is dropped.
struct ChainList: View {
    @EnvironmentObject private var model: AppModel
    let slots: [SlotState]
    let replace: (Int) -> Void

    static let rowHeight: CGFloat = 46

    @State private var draggingUID: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var settling = false
    @GestureState private var gestureActive = false

    private var fromIndex: Int? { draggingUID.flatMap { uid in slots.firstIndex { $0.uid == uid } } }

    private var targetIndex: Int? {
        guard let from = fromIndex else { return nil }
        let steps = Int((dragOffset / Self.rowHeight).rounded())
        return min(max(from + steps, 0), slots.count - 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(slots.enumerated()), id: \.element.uid) { index, slot in
                let lifted = slot.uid == draggingUID

                SlotRow(index: index, number: position(of: index) + 1, slot: slot, count: slots.count,
                        replace: { replace(index) }, lifted: lifted, dragActive: draggingUID != nil)
                    .frame(height: Self.rowHeight)
                    .offset(y: lifted ? dragOffset : CGFloat(position(of: index) - index) * Self.rowHeight)
                    .animation(lifted ? nil : .easeOut(duration: 0.2), value: targetIndex)
                    .zIndex(lifted ? 1 : 0)
                    .gesture(dragGesture(for: slot, at: index).exclusively(before: TapGesture().onEnded { open(slot, at: index) }))
            }
        }
        .background(alignment: .top) { separators }
        .onChange(of: gestureActive) { active in
            if !active { finishDrag() }   // also covers a drag the system cancelled
        }
    }

    /// Where the row at `index` shows up right now, counting the dragged plugin's would-be position.
    private func position(of index: Int) -> Int {
        guard let from = fromIndex, let to = targetIndex else { return index }
        if index == from { return to }
        if from < to, index > from, index <= to { return index - 1 }
        if to < from, index >= to, index < from { return index + 1 }
        return index
    }

    /// Separators stay put while rows move over them.
    private var separators: some View {
        VStack(spacing: 0) {
            ForEach(0..<max(0, slots.count - 1), id: \.self) { _ in
                Color.clear.frame(height: Self.rowHeight - 1)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1).padding(.leading, 38)
            }
        }
    }

    private func dragGesture(for slot: SlotState, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard !settling else { return }
                if draggingUID == nil {
                    withAnimation(.easeOut(duration: 0.12)) { draggingUID = slot.uid }
                    NSCursor.closedHand.set()
                }
                guard draggingUID == slot.uid, let from = fromIndex else { return }

                // Keep it within the chain, with a little give at the ends.
                let top = -CGFloat(from) * Self.rowHeight - 10
                let bottom = CGFloat(slots.count - 1 - from) * Self.rowHeight + 10
                dragOffset = min(max(value.translation.height, top), bottom)
            }
            .onEnded { _ in finishDrag() }
    }

    private func finishDrag() {
        guard !settling, let from = fromIndex, let to = targetIndex else { return }
        settling = true
        NSCursor.arrow.set()

        // Glide into the gap, then reorder for real with no animation: the rows are already where they belong.
        withAnimation(.easeOut(duration: 0.15)) { dragOffset = CGFloat(to - from) * Self.rowHeight }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if to != from { model.moveSlots(from: [from], to: to > from ? to + 1 : to) }
                draggingUID = nil
                dragOffset = 0
            }
            settling = false
        }
    }

    private func open(_ slot: SlotState, at index: Int) {
        guard draggingUID == nil, slot.error.isEmpty, !slot.loading else { return }
        model.openEditor(at: index)
    }
}

// MARK: - Mute

/// The big mute button at the bottom of the window. Also on ⌥⌘M and the headphones icon in the menu bar.
struct MuteButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let muted = model.state.muted

        Button { model.setMuted(!muted) } label: {
            HStack(spacing: 14) {
                Image(systemName: muted ? "headphones.slash" : "headphones")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(muted ? Color.white : Color.green)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(muted ? "Muted" : "Monitoring On")
                        .font(.system(size: 15, weight: .semibold))
                    Text(muted ? "The singer hears nothing from this app. Click to unmute."
                               : "Click to mute the singer's headphones.")
                        .font(.caption)
                        .opacity(0.75)
                }

                Spacer(minLength: 8)

                Text("⌥⌘M")
                    .font(.caption.monospaced())
                    .opacity(0.55)
            }
            .foregroundStyle(muted ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(muted ? AnyShapeStyle(Color.red.gradient) : AnyShapeStyle(Color.primary.opacity(0.07)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(muted ? 0 : 0.08))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .animation(.easeOut(duration: 0.12), value: muted)
        .accessibilityLabel(muted ? "Unmute headphones" : "Mute headphones")
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Chains menu

struct ChainMenu: View {
    @EnvironmentObject private var model: AppModel
    let saveAs: () -> Void
    let delete: (String) -> Void
    let save: () -> Void

    var body: some View {
        Menu {
            Section("Saved Chains") {
                if model.state.chains.isEmpty {
                    Text("None yet")
                }
                ForEach(model.state.chains, id: \.self) { name in
                    Button {
                        model.loadChain(name)
                    } label: {
                        if name == model.state.chainName { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
            Divider()
            Button("Save", action: save)
            Button("Save As…", action: saveAs)
            Button("New Chain") { model.newChain() }
            if !model.state.chainName.isEmpty {
                Divider()
                Button("Delete “\(model.state.chainName)”…") { delete(model.state.chainName) }
            }
            Button("Show Chains in Finder") { model.revealChains() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(Color.accentColor)
                Text(model.state.chainName.isEmpty ? "Untitled Chain" : model.state.chainName)
                    .fontWeight(.semibold)
            }
        }
        .help("Saved chains")
    }
}

struct SaveChainSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    let onSave: (String) -> Void

    init(initialName: String, onSave: @escaping (String) -> Void) {
        _name = State(initialValue: initialName)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Chain").font(.headline)
            Text("Saves every plugin and its settings, so you can bring this sound back in one click.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name, e.g. “Maya – clean vocal”", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}

struct SettingsButton: View {
    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { Image(systemName: "gearshape") }
                .help("Audio and plugin settings (⌘,)")
        } else {
            Button {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Audio and plugin settings (⌘,)")
        }
    }
}
