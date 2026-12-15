import AVFoundation
import AppKit
import Combine

// MARK: - What the engine reports (decoded from esec_state_json / esec_plugins_json)

struct OutputPair: Decodable, Hashable {
    let left: Int
    let names: String
}

struct SlotState: Decodable, Identifiable, Hashable {
    let uid: Int
    let name: String
    let maker: String
    let format: String
    let bypassed: Bool
    let loading: Bool
    let error: String
    let latencyMs: Double
    let editorOpen: Bool
    var id: Int { uid }
}

struct ScanState: Decodable, Hashable {
    var running = false
    var progress = 0.0
    var current = ""
    var effectCount = 0
    var skipped: [String] = []
}

struct EngineState: Decodable {
    var audioStarted = false
    var error = ""
    var devices: [String] = []
    var device = ""
    var sampleRate = 48000.0
    var sampleRates: [Double] = []
    var bufferSize = 64
    var bufferSizes: [Int] = []
    var inputs: [String] = []
    var inputChannel = 0
    var stereoInput = false
    var inputRight = 1
    var outputs: [OutputPair] = []
    var outputLeft = 0
    var gainDb = 0.0
    var muted = false
    var slots: [SlotState] = []
    var maxSlots = 16
    var chainName = ""
    var chains: [String] = []
    var scan = ScanState()
}

struct PluginInfo: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let maker: String
    let format: String
    let category: String
    let favorite: Bool
}

// MARK: - The app's model: owns the engine for the lifetime of the app

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state = EngineState()
    @Published private(set) var plugins: [PluginInfo] = []
    @Published var micDenied = false

    let meters = MeterModel()

    init() {
        let context = Unmanaged.passUnretained(self).toOpaque()

        esec_init({ context, what in
            guard let context else { return }
            let model = Unmanaged<AppModel>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { model.engineChanged(what) }
        }, context)

        refreshState()
        refreshPlugins()
        requestMicThenStartAudio()
    }

    func shutdown() {
        meters.stop()
        esec_shutdown()
    }

    private func engineChanged(_ what: Int32) {
        if what & 1 != 0 { refreshState() }
        if what & 2 != 0 { refreshPlugins() }
    }

    private func refreshState() {
        guard let json = esec_state_json(),
              let decoded = try? JSONDecoder().decode(EngineState.self, from: Data(String(cString: json).utf8))
        else { return }
        state = decoded
    }

    private func refreshPlugins() {
        guard let json = esec_plugins_json(),
              let decoded = try? JSONDecoder().decode([PluginInfo].self, from: Data(String(cString: json).utf8))
        else { return }
        plugins = decoded
    }

    // Opening the interface's inputs blocks until macOS has an answer about mic access,
    // so ask first and open the device afterwards.
    private func requestMicThenStartAudio() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            esec_start_audio()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    self.micDenied = !granted
                    esec_start_audio()
                }
            }
        default:
            micDenied = true
            esec_start_audio()
        }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Audio setup

    func setDevice(_ name: String) { esec_set_device(name) }
    func setSampleRate(_ rate: Double) { esec_set_sample_rate(rate) }
    func setBufferSize(_ samples: Int) { esec_set_buffer_size(Int32(samples)) }
    func setInput(_ channel: Int) { esec_set_input_channel(Int32(channel)) }
    func setInputRight(_ channel: Int) { esec_set_input_right(Int32(channel)) }
    func setStereoInput(_ stereo: Bool) {
        state.stereoInput = stereo   // show it right away
        esec_set_stereo_input(stereo ? 1 : 0)
    }
    func setOutput(_ left: Int) { esec_set_output_left(Int32(left)) }
    func setMuted(_ muted: Bool) {
        state.muted = muted   // show it right away
        esec_set_muted(muted ? 1 : 0)
    }
    func resetDropouts() { esec_reset_dropouts() }

    /// Called continuously while the slider moves; the engine only stores a number.
    func setGain(_ db: Double) {
        state.gainDb = db
        esec_set_gain_db(Float(db))
    }

    // MARK: Chain

    var chainIsFull: Bool { state.slots.count >= state.maxSlots }

    func addPlugin(_ plugin: PluginInfo, at index: Int? = nil) {
        esec_insert_plugin(Int32(index ?? state.slots.count), plugin.id)
    }

    func replacePlugin(at index: Int, with plugin: PluginInfo) { esec_replace_plugin(Int32(index), plugin.id) }
    func removeSlot(at index: Int) { esec_remove_slot(Int32(index)) }
    /// Plugin windows are built on the next turn of the main loop, outside SwiftUI's own event handling:
    /// some plugins (Velvet) crash if their UI is created in the middle of a SwiftUI update.
    func openEditor(at index: Int) {
        DispatchQueue.main.async { esec_open_editor(Int32(index)) }
    }

    func setActive(_ active: Bool, at index: Int) { esec_set_bypassed(Int32(index), active ? 0 : 1) }

    func moveSlots(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        let to = destination > from ? destination - 1 : destination
        guard to != from else { return }
        state.slots.move(fromOffsets: source, toOffset: destination)   // show it right away
        esec_move_slot(Int32(from), Int32(to))
    }

    func setFavorite(_ plugin: PluginInfo, _ favorite: Bool) { esec_set_favorite(plugin.id, favorite ? 1 : 0) }

    // MARK: Saved chains

    func newChain() { esec_new_chain() }
    func saveChain(as name: String) { esec_save_chain(name) }
    func loadChain(_ name: String) { esec_load_chain(name) }
    func deleteChain(_ name: String) { esec_delete_chain(name) }
    func revealChains() { esec_reveal_chains_folder() }

    // MARK: Scanning

    func scan(everything: Bool = false) { esec_start_scan(everything ? 1 : 0) }
    func cancelScan() { esec_cancel_scan() }
    func retrySkipped() { esec_retry_skipped() }
}

// MARK: - Meters and the status line

/// Polls the engine's levels 30 times a second, but only while the window can actually be seen,
/// and only publishes when something visibly changed, so an idle or hidden window costs next to nothing.
@MainActor
final class MeterModel: ObservableObject {
    /// What the toolbar badge shows. Changes rarely, so it can drive SwiftUI.
    @Published private(set) var status = Status()

    /// Numbers that move all the time and are only shown in the details popover. Kept in their own
    /// object, so they redraw nothing while the popover is closed.
    let details = Details()

    struct Status: Equatable {
        var running = false
        var roundTripMs = 0.0
        var pluginMs = 0.0
        var dropouts = 0
        var recentDropout = false
    }

    final class Details: ObservableObject {
        @Published fileprivate(set) var cpuPercent = 0
    }

    enum Channel { case input, output }

    /// The meters are drawn with Core Animation layers and updated directly from the timer, so a level
    /// change never makes SwiftUI lay out the window again.
    private weak var inputView: LevelMeterNSView?
    private weak var outputView: LevelMeterNSView?

    func attach(_ view: LevelMeterNSView, to channel: Channel) {
        switch channel {
        case .input: inputView = view; view.set(db: inputDb, holdDb: inputHoldDb)
        case .output: outputView = view; view.set(db: outputDb, holdDb: outputHoldDb)
        }
    }

    private var inputDb = -100.0, outputDb = -100.0
    private var inputHoldDb = -100.0, outputHoldDb = -100.0

    private var timer: Timer?
    private var ticks = 0
    private var lastDropouts = 0
    private var dropoutFlashUntil = Date.distantPast
    private var inputHoldTicks = 0, outputHoldTicks = 0

    var isVisible = false {
        didSet {
            guard isVisible != oldValue else { return }
            isVisible ? start() : stop()
        }
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.005
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let m = esec_get_meters()

        if update(level: &inputDb, hold: &inputHoldDb, holdTicks: &inputHoldTicks, peak: m.inputPeak) {
            inputView?.set(db: inputDb, holdDb: inputHoldDb)
        }
        if update(level: &outputDb, hold: &outputHoldDb, holdTicks: &outputHoldTicks, peak: m.outputPeak) {
            outputView?.set(db: outputDb, holdDb: outputHoldDb)
        }

        // The status changes slowly; 4 times a second is plenty.
        ticks += 1
        guard ticks % 8 == 0 else { return }

        let dropouts = Int(m.dropouts)
        if dropouts > lastDropouts { dropoutFlashUntil = Date().addingTimeInterval(3) }
        lastDropouts = dropouts

        let new = Status(running: m.running != 0,
                         roundTripMs: (m.roundTripMs * 10).rounded() / 10,
                         pluginMs: (m.pluginLatencyMs * 10).rounded() / 10,
                         dropouts: dropouts,
                         recentDropout: Date() < dropoutFlashUntil)
        if new != status { status = new }

        let cpu = Int((m.cpu * 100).rounded())
        if cpu != details.cpuPercent { details.cpuPercent = cpu }
    }

    /// Fast attack, ~20 dB/s release, peak hold for 1.5 s. Returns true only when the bar moves visibly.
    private func update(level: inout Double, hold: inout Double, holdTicks: inout Int, peak: Float) -> Bool {
        let db = peak > 0 ? max(-100, 20 * log10(Double(peak))) : -100
        var newLevel = db > level ? db : max(db, level - 0.7)
        if newLevel < -60 { newLevel = -100 }

        var newHold = hold
        if db >= hold { newHold = db; holdTicks = 45 }
        else if holdTicks > 0 { holdTicks -= 1 }
        else { newHold = max(newLevel, hold - 1) }
        if newHold < -60 { newHold = -100 }

        var changed = false
        if abs(newLevel - level) > 0.2 || (newLevel == -100) != (level == -100) { level = newLevel; changed = true }
        if abs(newHold - hold) > 0.2 || (newHold == -100) != (hold == -100) { hold = newHold; changed = true }
        return changed
    }
}
