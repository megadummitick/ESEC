import SwiftUI
import AppKit

// MARK: - Meters

struct InputMeter: View {
    let meters: MeterModel
    var body: some View { MeterBar(meters: meters, channel: .input) }
}

struct OutputMeter: View {
    let meters: MeterModel
    var body: some View { MeterBar(meters: meters, channel: .output) }
}

struct MeterBar: NSViewRepresentable {
    let meters: MeterModel
    let channel: MeterModel.Channel

    func makeNSView(context: Context) -> LevelMeterNSView {
        let view = LevelMeterNSView()
        meters.attach(view, to: channel)
        return view
    }

    func updateNSView(_ view: LevelMeterNSView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LevelMeterNSView, context: Context) -> CGSize? {
        CGSize(width: max(160, proposal.width ?? 160), height: 6)
    }
}

/// A horizontal level meter from -60 to 0 dBFS: green, then yellow from -12, red from -3, with a peak-hold line.
/// Drawn with Core Animation layers that are moved directly, without going through SwiftUI.
final class LevelMeterNSView: NSView {
    private let track = CALayer()
    private let fill = CAGradientLayer()
    private let fillMask = CALayer()
    private let holdLine = CALayer()
    private var db = -100.0, holdDb = -100.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.locations = [0, 0.78, 0.82, 0.93, 0.96]
        fill.mask = fillMask
        fillMask.backgroundColor = CGColor(gray: 0, alpha: 1)
        for l in [track, fill, fillMask, holdLine] { l.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()] }
        layer?.addSublayer(track)
        layer?.addSublayer(fill)
        layer?.addSublayer(holdLine)

        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Level")
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        place()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func set(db: Double, holdDb: Double) {
        self.db = db
        self.holdDb = holdDb
        place()
    }

    private func fraction(_ db: Double) -> CGFloat { CGFloat(min(1, max(0, (db + 60) / 60))) }

    private func place() {
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = bounds
        track.cornerRadius = h / 2
        fill.frame = bounds
        fillMask.frame = CGRect(x: 0, y: 0, width: w * fraction(db), height: h)
        fillMask.cornerRadius = h / 2
        holdLine.isHidden = holdDb <= -60
        holdLine.frame = CGRect(x: max(0, w * fraction(holdDb) - 2), y: 0, width: 2, height: h)
        holdLine.cornerRadius = 1
        holdLine.backgroundColor = holdDb > -3 ? NSColor.systemRed.cgColor : resolved(NSColor.labelColor.withAlphaComponent(0.7))
        CATransaction.commit()
    }

    private func resolved(_ color: NSColor) -> CGColor {
        var result = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result
    }

    private func applyColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.backgroundColor = resolved(.quaternaryLabelColor)
        let green = resolved(.systemGreen), yellow = resolved(.systemYellow), red = resolved(.systemRed)
        fill.colors = [green, green, yellow, yellow, red]
        CATransaction.commit()
        place()
    }
}

// MARK: - Status

/// Round-trip latency at a glance; click for the details. Turns red when the app drops out.
struct StatusPill: View {
    @ObservedObject var meters: MeterModel
    @State private var showingDetails = false

    private var status: MeterModel.Status { meters.status }

    private var color: Color {
        if !status.running || status.recentDropout { return .red }
        if status.roundTripMs > 8 { return .yellow }
        return .green
    }

    var body: some View {
        Button { showingDetails.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(status.running ? String(format: "%.1f ms", status.roundTripMs) : "No audio")
                    .monospacedDigit()
                if status.dropouts > 0 {
                    Text("· \(status.dropouts) dropout\(status.dropouts == 1 ? "" : "s")")
                        .foregroundStyle(status.recentDropout ? Color.red : Color.secondary)
                }
            }
            .font(.callout)
        }
        .help("Time from the microphone to the headphones")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            StatusDetails(meters: meters)
        }
    }
}

struct StatusDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var meters: MeterModel
    @ObservedObject var details: MeterModel.Details

    init(meters: MeterModel) {
        self.meters = meters
        self.details = meters.details
    }

    var body: some View {
        let s = meters.status
        VStack(alignment: .leading, spacing: 12) {
            Text("Monitoring").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Mic to headphones", s.running ? String(format: "%.1f ms", s.roundTripMs) : "–")
                row("Added by plugins", String(format: "%.1f ms", s.pluginMs))
                row("Buffer", "\(model.state.bufferSize) samples")
                row("Audio load", "\(details.cpuPercent) %")
                row("Dropouts", "\(s.dropouts)")
            }
            Text(s.roundTripMs > 8
                 ? "Above about 8 ms some singers start to hear a slap. Try a smaller buffer, or plugins with less latency."
                 : "Under about 8 ms feels instant to most singers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Reset Dropouts") { model.resetDropouts() }
                Spacer()
                SettingsButtonLabelled()
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

struct SettingsButtonLabelled: View {
    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { Text("Audio Settings…") }
        } else {
            Button("Audio Settings…") { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        }
    }
}

// MARK: - Window visibility

/// Reports whether the window is actually on screen (not minimised, hidden or fully covered),
/// so the meters can stop updating when nobody can see them.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: VisibilityView, context: Context) {
        nsView.onChange = onChange
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { onChange?(false); return }

            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                              object: window, queue: .main) { [weak self] _ in
                self?.report()
            }
            report()
        }

        private func report() {
            onChange?(window?.occlusionState.contains(.visible) ?? false)
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
