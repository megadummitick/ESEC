import AppKit
import CryptoKit
import Foundation

/// Updates ESEC from its GitHub releases.
///
/// Every release has an `update.json` (version, notes, link to `ESEC.zip`, and an Ed25519 signature of that zip,
/// made with the maintainer's private key by `release.sh`). The app reads the latest one, and if it's newer,
/// downloads the zip, checks the signature against the public key below, swaps the app in place and reopens.
/// A zip that isn't signed with the matching private key is never installed.
@MainActor
final class Updater: ObservableObject {
    static let repository = "megadummitick/ESEC"
    static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    /// The latest release's update.json. A plain download link rather than the GitHub API, which only
    /// allows 60 requests an hour per network: a whole school shares one.
    /// For testing a release before publishing it: `defaults write io.github.megadummitick.esec UpdateFeedURL <url>`.
    /// Harmless if misused: whatever the feed points to must still carry a valid signature.
    static var feed: URL {
        if let custom = UserDefaults.standard.string(forKey: "UpdateFeedURL"), let url = URL(string: custom) { return url }
        return URL(string: "https://github.com/\(repository)/releases/latest/download/update.json")!
    }
    /// Public half of the signing key (`swift Tools/update-signing.swift public ~/.esec/update-signing-key`).
    static let publicKey = "t0T/TdYcalw7RxCk05SG+bj7TfkCZP9ovADFIytbKLA="

    struct Release: Decodable, Equatable {
        let version: String
        let notes: String
        let zip: URL
        let signature: String
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published var bannerHidden = false

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    @Published var checksAutomatically: Bool = UserDefaults.standard.object(forKey: "checksAutomatically") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: "checksAutomatically") }
    }

    private var lastCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    private var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: "skippedVersion") }
        set { UserDefaults.standard.set(newValue, forKey: "skippedVersion") }
    }

    var availableRelease: Release? {
        if case .available(let release) = phase { return release }
        return nil
    }

    /// Updating swaps the app on disk, which needs a folder we can write to. Not the case when the app runs
    /// straight from the disk image, or from the read-only copy macOS makes of apps opened from Downloads.
    var canInstallInPlace: Bool {
        let app = Bundle.main.bundleURL
        if app.path.contains("/AppTranslocation/") { return false }
        if let values = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]), values.volumeIsReadOnly == true { return false }
        return FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }

    // MARK: Checking

    /// At launch: at most once a day, quietly. Only shows something if there's an update.
    func checkOnLaunchIfDue() {
        guard checksAutomatically else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 20 * 60 * 60 { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        switch phase {
        case .checking, .downloading, .installing: return
        default: break
        }
        phase = .checking

        do {
            var request = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("ESEC/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)

            if (response as? HTTPURLResponse)?.statusCode == 404 {   // no release published yet
                lastCheck = Date()
                phase = .upToDate
                return
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }

            let release = try JSONDecoder().decode(Release.self, from: data)
            lastCheck = Date()

            if Self.isVersion(release.version, newerThan: currentVersion)
                && (userInitiated || release.version != skippedVersion) {
                bannerHidden = false
                phase = .available(release)
            } else {
                phase = .upToDate
            }
        } catch {
            phase = userInitiated ? .failed("Couldn't check for updates. Are you online?") : .idle
        }
    }

    func skip(_ release: Release) {
        skippedVersion = release.version
        phase = .upToDate
    }

    /// Hides the banner until the next check.
    func later() { bannerHidden = true }

    func dismissError() { phase = .idle }

    // MARK: Installing

    func install(_ release: Release) async {
        guard canInstallInPlace else {
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }

        phase = .downloading(0)
        do {
            let zip = try await download(release.zip)
            defer { try? FileManager.default.removeItem(at: zip) }

            phase = .installing
            try verifySignature(of: zip, signature: release.signature)
            let newApp = try await unpack(zip, expecting: release.version)
            try replaceRunningApp(with: newApp)
            relaunch()
        } catch let error as UpdateError {
            phase = .failed(error.message)
        } catch {
            phase = .failed("The update couldn't be installed: \(error.localizedDescription)")
        }
    }

    private func download(_ url: URL) async throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("ESEC-update-\(UUID().uuidString).zip")

        return try await withCheckedThrowingContinuation { continuation in
            var observation: NSKeyValueObservation?
            let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                observation?.invalidate()
                if let error { continuation.resume(throwing: error); return }
                guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    continuation.resume(throwing: UpdateError.server); return
                }
                do {
                    try FileManager.default.moveItem(at: location, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                let fraction = progress.fractionCompleted
                Task { @MainActor [weak self] in
                    if case .downloading = self?.phase { self?.phase = .downloading(fraction) }
                }
            }
            task.resume()
        }
    }

    private func verifySignature(of zip: URL, signature: String) throws {
        guard let keyData = Data(base64Encoded: Self.publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signatureData = Data(base64Encoded: signature),
              let data = try? Data(contentsOf: zip),
              key.isValidSignature(signatureData, for: data) else {
            throw UpdateError.badSignature
        }
    }

    /// Unzips next to the running app (same disk, so the swap is a rename) and checks it's really ESEC.
    private func unpack(_ zip: URL, expecting version: String) async throws -> URL {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: Bundle.main.bundleURL, create: true)
        guard await run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path]) else { throw UpdateError.corrupt }

        let app = folder.appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateError.corrupt
        }
        guard await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else { throw UpdateError.corrupt }
        return app
    }

    private func replaceRunningApp(with newApp: URL) throws {
        // macOS lets a running app's bundle be replaced: the old code stays in memory until it quits.
        do {
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: newApp)
        } catch {
            throw UpdateError.noPermission
        }
    }

    /// Reopens the app once this copy has quit.
    private func relaunch() {
        let script = "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundleURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func run(_ tool: String, _ arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch { continuation.resume(returning: false) }
        }
    }

    // MARK: Helpers

    /// "1.10.0" > "1.9.2". Missing parts count as 0.
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private enum UpdateError: Error {
        case server, badSignature, corrupt, noPermission

        var message: String {
            switch self {
            case .server: return "The download didn't work. Try again in a minute."
            case .badSignature: return "The download isn't signed by ESEC's maintainer, so it wasn't installed."
            case .corrupt: return "The download was damaged, so it wasn't installed. Try again."
            case .noPermission: return "ESEC couldn't replace itself. Move it to the Applications folder and try again."
            }
        }
    }
}
