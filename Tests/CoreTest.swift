// Headless test of the engine core through the same C interface the app uses: adding, moving, bypassing,
// replacing and removing plugins, the 16-plugin limit, favorites, and saving / loading chains.
// Uses Apple's built-in AUs, a scratch settings folder (your real settings are only read, to copy the plugin
// list so no scan is needed) and no audio device.
//   ./build/CoreTest

import Foundation

var failures = 0

func check(_ ok: Bool, _ what: String) {
    print(ok ? "  PASS  \(what)" : "  FAIL  \(what)")
    if !ok { failures += 1 }
}

func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func state() -> [String: Any] {
    let json = String(cString: esec_state_json())
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

func slots() -> [[String: Any]] { state()["slots"] as? [[String: Any]] ?? [] }
func names() -> [String] { slots().compactMap { $0["name"] as? String } }

func plugins() -> [[String: Any]] {
    let json = String(cString: esec_plugins_json())
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
}

func pluginId(_ name: String) -> String {
    plugins().first { ($0["name"] as? String) == name && ($0["maker"] as? String) == "Apple" }?["id"] as? String ?? ""
}

/// Waits until no slot is loading (plugins load asynchronously on the main thread).
func waitForLoads(timeout: Double = 15) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    repeat {
        pump(0.05)
        if !slots().contains(where: { ($0["loading"] as? Bool) == true }) { return true }
    } while Date() < end
    return false
}

// MARK: Scratch settings with a copy of the real plugin list

let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("esec-coretest-\(getpid())")
try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }

let realSettings = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ESEC/ESEC.settings")

guard let real = try? String(contentsOf: realSettings, encoding: .utf8),
      let range = real.range(of: #"<VALUE name="knownPlugins">[\s\S]*?</VALUE>"#, options: .regularExpression) else {
    print("No plugin list in \(realSettings.path): run the app and scan once first.")
    exit(1)
}

let testSettings = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<PROPERTIES>\n\(real[range])\n</PROPERTIES>\n"
try! testSettings.write(to: scratch.appendingPathComponent("ESEC.settings"), atomically: true, encoding: .utf8)
setenv("ESEC_SETTINGS_DIR", scratch.path, 1)
setenv("ESEC_NO_AUDIO", "1", 1)

// MARK: Run

var notifications = 0
esec_init({ _, _ in notifications += 1 }, nil)
esec_start_audio()
pump(0.3)

print("Start")
check(state()["audioStarted"] as? Bool == true, "core started")
check(slots().isEmpty, "chain starts empty")
check(plugins().count > 10, "plugin list loaded (\(plugins().count) effects)")
check(state()["scan"].flatMap { ($0 as? [String: Any])?["running"] as? Bool } == false, "no scan started (list already known)")

let delay = pluginId("AUDelay"), bandpass = pluginId("AUBandpass"), filter = pluginId("AUFilter")
check(!delay.isEmpty && !bandpass.isEmpty && !filter.isEmpty, "found AUDelay, AUBandpass, AUFilter")

print("Building a chain")
esec_insert_plugin(0, delay)
esec_insert_plugin(1, bandpass)
esec_insert_plugin(0, filter)
check(waitForLoads(), "plugins finished loading")
check(names() == ["AUFilter", "AUDelay", "AUBandpass"], "insert at positions: \(names())")
check(slots().allSatisfy { ($0["error"] as? String) == "" }, "no load errors")
check(notifications > 0, "UI was notified of changes (\(notifications) times)")

esec_move_slot(0, 2)
check(names() == ["AUDelay", "AUBandpass", "AUFilter"], "move first to last: \(names())")

esec_set_bypassed(1, 1)
check(slots()[1]["bypassed"] as? Bool == true && slots()[0]["bypassed"] as? Bool == false, "bypass the second plugin")

let uids = slots().compactMap { $0["uid"] as? Int }
check(Set(uids).count == 3, "every slot has its own uid")

print("Favorites")
esec_set_favorite(delay, 1)
pump(0.1)
check(plugins().first { $0["id"] as? String == delay }?["favorite"] as? Bool == true, "AUDelay is a favorite")
esec_set_favorite(bandpass, 1)
esec_set_favorite(bandpass, 0)
pump(0.1)
check(plugins().first { $0["id"] as? String == bandpass }?["favorite"] as? Bool == false, "un-favorite AUBandpass")

print("Saved chains")
esec_save_chain("Test Chain")
pump(0.1)
check((state()["chains"] as? [String]) == ["Test Chain"] && state()["chainName"] as? String == "Test Chain", "save as “Test Chain”")
check(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("Chains/Test Chain.chain").path), "chain file written")

esec_new_chain()
pump(0.1)
check(slots().isEmpty && state()["chainName"] as? String == "", "new chain is empty and untitled")

esec_load_chain("Test Chain")
check(waitForLoads(), "loaded chain's plugins finished loading")
check(names() == ["AUDelay", "AUBandpass", "AUFilter"], "load restores the order: \(names())")
check(slots()[1]["bypassed"] as? Bool == true, "load restores bypass")
check(state()["chainName"] as? String == "Test Chain", "loaded chain is the current chain")

print("Replace and remove")
esec_replace_plugin(0, filter)
check(waitForLoads(), "replacement finished loading")
check(names() == ["AUFilter", "AUBandpass", "AUFilter"], "replace the first plugin: \(names())")

esec_remove_slot(1)
check(names() == ["AUFilter", "AUFilter"], "remove the middle plugin: \(names())")

print("Limit")
for _ in 0..<20 { esec_insert_plugin(Int32(slots().count), delay) }
check(waitForLoads(timeout: 30), "16 plugins finished loading")
check(slots().count == 16, "chain stops at 16 plugins (\(slots().count))")
esec_insert_plugin(0, delay)
check(slots().count == 16, "a 17th insert is ignored")

print("Settings on disk")
pump(1.2)   // the core writes settings on a 2 Hz timer
let saved = (try? String(contentsOf: scratch.appendingPathComponent("ESEC.settings"), encoding: .utf8)) ?? ""
check(saved.contains("name=\"favorites\"") && saved.contains(delay.replacingOccurrences(of: "&", with: "&amp;")), "favorites saved")
check(saved.components(separatedBy: "<SLOT ").count - 1 == 16, "current chain (16 plugins) saved for next launch")

esec_shutdown()
print(failures == 0 ? "\nAll core tests passed" : "\n\(failures) core test(s) FAILED")
exit(failures == 0 ? 0 : 1)
