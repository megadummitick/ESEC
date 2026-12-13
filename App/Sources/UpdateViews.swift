import SwiftUI

/// The update banner at the top of the main window. Shown when a check finds a newer version,
/// and while it downloads and installs.
struct UpdateBanner: View {
    @EnvironmentObject private var updater: Updater
    @EnvironmentObject private var model: AppModel
    @State private var showingNotes = false

    var body: some View {
        switch updater.phase {
        case .available(let release) where !updater.bannerHidden:
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ESEC \(release.version) is available").font(.headline)
                        Button("What's new") { showingNotes = true }
                            .buttonStyle(.link)
                            .font(.callout)
                            .popover(isPresented: $showingNotes, arrowEdge: .bottom) { ReleaseNotes(release: release) }
                    }
                    Spacer()
                    Button("Later") { updater.later() }
                    Button(updater.canInstallInPlace ? "Update" : "Download") {
                        Task { await updater.install(release) }
                    }
                    .buttonStyle(.borderedProminent)
                    .help(updater.canInstallInPlace
                          ? "Downloads the update, then ESEC quits and reopens. Monitoring stops for a few seconds."
                          : "ESEC isn't in a folder it can update itself in, so this opens the download page.")
                }
                .padding(.vertical, 4)
            }

        case .downloading(let fraction):
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Downloading the update…").font(.headline)
                    ProgressView(value: fraction)
                }
                .padding(.vertical, 4)
            }

        case .installing:
            Section {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Installing. ESEC will reopen in a moment.")
                }
                .padding(.vertical, 4)
            }

        case .failed(let message):
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("OK") { updater.dismissError() }
                }
                .padding(.vertical, 4)
            }

        default:
            EmptyView()
        }
    }
}

struct ReleaseNotes: View {
    let release: Updater.Release

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("What's new in \(release.version)").font(.headline)
                Text(LocalizedStringKey(release.notes))
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 340)
        .frame(maxHeight: 320)
    }
}

/// Settings › Updates.
struct UpdateSettings: View {
    @EnvironmentObject private var updater: Updater

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed version", value: updater.currentVersion)
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)

                HStack {
                    status
                    Spacer()
                    actionButton
                }
            } footer: {
                Text("Updates come from ESEC's GitHub releases and are only installed if they're signed by its maintainer. Installing quits and reopens ESEC, so monitoring stops for a few seconds; don't update in the middle of a take.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Link("Release notes and downloads on GitHub", destination: Updater.releasesPage)
            }
        }
        .formStyle(.grouped)
        .frame(height: 300)
    }

    @ViewBuilder private var status: some View {
        switch updater.phase {
        case .idle: Text("Not checked yet").foregroundStyle(.secondary)
        case .checking: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking…") }
        case .upToDate: Label("ESEC is up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .available(let r): Label("Version \(r.version) is available", systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .downloading(let f): ProgressView(value: f).frame(width: 180)
        case .installing: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Installing…") }
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var actionButton: some View {
        if case .available(let release) = updater.phase {
            Button(updater.canInstallInPlace ? "Update Now" : "Download") { Task { await updater.install(release) } }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Check Now") { Task { await updater.check(userInitiated: true) } }
                .disabled(updater.phase == .checking || updater.phase == .installing)
        }
    }
}

/// The answer to Check for Updates… in the app menu.
@MainActor
enum UpdateAlerts {
    static func showResult(of updater: Updater) {
        let alert = NSAlert()
        switch updater.phase {
        case .upToDate:
            alert.messageText = "ESEC is up to date"
            alert.informativeText = "You have the newest version, \(updater.currentVersion)."
            alert.runModal()

        case .failed(let message):
            alert.alertStyle = .warning
            alert.messageText = "Couldn't check for updates"
            alert.informativeText = message
            alert.runModal()

        case .available(let release):
            alert.messageText = "ESEC \(release.version) is available"
            alert.informativeText = "You have \(updater.currentVersion).\n\n\(release.notes)\n\nUpdating quits and reopens ESEC, so monitoring stops for a few seconds."
            alert.addButton(withTitle: updater.canInstallInPlace ? "Update" : "Download")
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Skip This Version")
            switch alert.runModal() {
            case .alertFirstButtonReturn: Task { await updater.install(release) }
            case .alertThirdButtonReturn: updater.skip(release)
            default: updater.later()
            }

        default:
            break
        }
    }
}
