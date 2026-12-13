import AppKit
import Combine

/// The headphones icon in the menu bar. One click mutes or unmutes the singer's headphones straight away
/// (no menu), and it doesn't bring this app to the front, so Ableton keeps the focus.
/// Right-click or Control-click shows a small menu.
@MainActor
final class MuteStatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var model: AppModel?
    private var cancellable: AnyCancellable?

    init(model: AppModel) {
        self.model = model
        super.init()

        item.autosaveName = "ESECMute"
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        cancellable = model.$state
            .map(\.muted)
            .removeDuplicates()
            .sink { [weak self] muted in self?.show(muted: muted) }
    }

    private func show(muted: Bool) {
        guard let button = item.button else { return }
        let image = NSImage(systemSymbolName: muted ? "headphones.slash" : "headphones",
                            accessibilityDescription: muted ? "Headphones muted" : "Headphones on")
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = muted ? .systemRed : nil
        button.toolTip = muted
            ? "ESEC: headphones muted. Click to unmute."
            : "ESEC: click to mute the headphones. Right-click for more."
    }

    @objc private func clicked() {
        guard let model else { return }
        let event = NSApp.currentEvent

        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu(muted: model.state.muted)
        } else {
            model.setMuted(!model.state.muted)
        }
    }

    private func showMenu(muted: Bool) {
        let menu = NSMenu()

        let mute = NSMenuItem(title: muted ? "Unmute Headphones" : "Mute Headphones", action: #selector(toggle), keyEquivalent: "")
        mute.target = self
        menu.addItem(mute)
        menu.addItem(.separator())

        let show = NSMenuItem(title: "Show ESEC", action: #selector(showWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        menu.addItem(NSMenuItem(title: "Quit ESEC", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))

        // Attaching the menu only for this click keeps a plain click free for muting.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func toggle() {
        guard let model else { return }
        model.setMuted(!model.state.muted)
    }

    @objc private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
            ?? NSApp.windows.first { $0.title == "ESEC" }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
}
