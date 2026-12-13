import SwiftUI

@main
struct ESECApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var updater = Updater()

    var body: some Scene {
        Window("ESEC", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(updater)
                .onAppear {
                    appDelegate.model = model
                    updater.checkOnLaunchIfDue()
                }
        }
        .defaultSize(width: 520, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(model: model, updater: updater) }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(updater)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel? {
        didSet {
            if let model, statusItem == nil { statusItem = MuteStatusItem(model: model) }
        }
    }

    private var statusItem: MuteStatusItem?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }
}

/// Menu bar commands. The sheets and prompts live in ContentView; these just ask for them.
struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    let updater: Updater
    @FocusedValue(\.chainActions) private var actions

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                Task { @MainActor in
                    await updater.check(userInitiated: true)
                    UpdateAlerts.showResult(of: updater)
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Chain") { model.newChain() }
                .keyboardShortcut("n")
            Button("Add Plugin…") { actions?.addPlugin() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(actions == nil || model.chainIsFull)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Chain") { actions?.save() }
                .keyboardShortcut("s")
                .disabled(actions == nil)
            Button("Save Chain As…") { actions?.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(actions == nil)
        }
        CommandMenu("Audio") {
            Button(model.state.muted ? "Unmute Headphones" : "Mute Headphones") { model.setMuted(!model.state.muted) }
                .keyboardShortcut("m", modifiers: [.command, .option])
        }
    }
}

struct ChainActions {
    var addPlugin: () -> Void
    var save: () -> Void
    var saveAs: () -> Void
}

private struct ChainActionsKey: FocusedValueKey { typealias Value = ChainActions }

extension FocusedValues {
    var chainActions: ChainActions? {
        get { self[ChainActionsKey.self] }
        set { self[ChainActionsKey.self] = newValue }
    }
}
