import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            AudioSettings()
                .tabItem { Label("Audio", systemImage: "hifispeaker") }
            PluginSettings()
                .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 520)
    }
}

struct AudioSettings: View {
    @EnvironmentObject private var model: AppModel

    private var state: EngineState { model.state }

    var body: some View {
        Form {
            Section {
                Picker("Interface", selection: Binding(get: { state.device }, set: { model.setDevice($0) })) {
                    if !state.devices.contains(state.device) {
                        Text(state.device.isEmpty ? "None" : state.device).tag(state.device)
                    }
                    ForEach(state.devices, id: \.self) { Text($0).tag($0) }
                }
            } footer: {
                Text("The interface the artist sings into. It can be the same one Ableton uses.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Sample Rate", selection: Binding(get: { state.sampleRate }, set: { model.setSampleRate($0) })) {
                    ForEach(state.sampleRates, id: \.self) { rate in
                        Text(rateText(rate)).tag(rate)
                    }
                }
                Picker("Buffer Size", selection: Binding(get: { state.bufferSize }, set: { model.setBufferSize($0) })) {
                    ForEach(state.bufferSizes, id: \.self) { size in
                        Text("\(size) samples  ·  \(String(format: "%.1f", Double(size) * 1000 / max(state.sampleRate, 1))) ms").tag(size)
                    }
                }
            } footer: {
                Text("The sample rate is shared by every app on the interface, so it must match Ableton's. The buffer size only affects ESEC: keep it small (32 or 64) here while Ableton runs at 512 or 1024 for the heavy session.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(height: 340)
    }

    private func rateText(_ rate: Double) -> String {
        let khz = rate / 1000
        return khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }
}

struct PluginSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingSkipped = false

    private var scan: ScanState { model.state.scan }

    var body: some View {
        Form {
            Section {
                LabeledContent("Effects found", value: "\(model.plugins.count)")

                if scan.running {
                    VStack(alignment: .leading, spacing: 8) {
                        ScanProgressRow(scan: scan)
                        HStack {
                            Spacer()
                            Button("Stop") { model.cancelScan() }
                        }
                    }
                } else {
                    HStack {
                        Button("Scan for New Plugins") { model.scan() }
                        Button("Rescan All") { model.scan(everything: true) }
                            .help("Forget the list and check every plugin again (takes a few minutes)")
                    }
                }
            } footer: {
                Text("Plugins are checked one at a time in a separate helper, so one that crashes or hangs can't take the app down. Each plugin you have as both AU and VST3 is listed once, as the AU.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                DisclosureGroup(isExpanded: $showingSkipped) {
                    if scan.skipped.isEmpty {
                        Text("None").foregroundStyle(.secondary)
                    } else {
                        ForEach(scan.skipped, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                } label: {
                    LabeledContent("Skipped plugins", value: "\(scan.skipped.count)")
                }
                Button("Try Skipped Plugins Again") { model.retrySkipped() }
                    .disabled(scan.running || scan.skipped.isEmpty)
            } footer: {
                Text("Skipped: plugins that crashed, hung or failed while being checked, and tools that don't work on a live voice (Melodyne, VocAlign, Waves Nx, ARA bridges…).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(height: 420)
    }
}
