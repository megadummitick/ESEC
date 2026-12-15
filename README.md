<p align="center"><img src="docs/icon.png" width="128" alt="ESEC icon"></p>

<h1 align="center">ESEC</h1>
<p align="center"><b>Every Sound card Ever Console</b><br>
Low-latency vocal monitoring with plugins, on any audio interface, next to your DAW.</p>

---

ESEC gives a singer Auto-Tune, compression and reverb in their headphones with almost no delay, the way an expensive DSP console does, on whatever interface you already own (Audient, Focusrite Scarlett, MOTU, anything macOS sees).

It runs beside Ableton, Logic or any other DAW. Your DAW keeps a big buffer for a heavy session and records the clean, dry vocal. ESEC runs its own tiny buffer (16–64 samples) and sends the processed voice to the headphones.

- Up to 16 AU or VST3 plugins in a chain. Click to open, drag to reorder, switch to bypass.
- Favorite plugins, and saved chains you can bring back in one click.
- One-click mute from the menu bar, even while your DAW is in front.
- Shows the real round-trip latency, plugin latency and dropouts.
- Light on the CPU, and updates itself from this repository.

Requires macOS 13 or later on Apple silicon.

## Installing

1. Download **ESEC-x.y.z.dmg** from the [latest release](https://github.com/megadummitick/ESEC/releases/latest).
2. Open it and drag **ESEC** into **Applications**.
3. Open ESEC from Applications. Because ESEC isn't notarized by Apple (that needs a paid developer account), macOS says it can't check it for malware the first time:
   - Click **Done**, then open **System Settings › Privacy & Security**, scroll down to *"ESEC" was blocked…* and click **Open Anyway**.
   - Or run this once in Terminal instead:
     ```bash
     xattr -dr com.apple.quarantine /Applications/ESEC.app
     ```
4. Allow microphone access when asked. ESEC can't hear the interface's inputs without it.

The first time, ESEC also scans your plugins in the background. That can take a few minutes with a big plugin collection.

**Updates:** ESEC checks this repository once a day and shows a banner when there's a new version. Click **Update** and it downloads, installs and reopens by itself. You can also use **ESEC › Check for Updates…** or **Settings › Updates**. An update is only installed if it's signed with the project's release key, so a tampered download is refused.

## How it works

macOS lets each app use its own buffer size on the same interface, and it adds up the outputs of every app playing to the same channels. So:

```
mic in ──┬──> ESEC (16–64 samples) ──> up to 16 plugins ──> volume ──┐
         │                                                            ├──> headphone outputs
         └──> your DAW (512–2048 samples, records the dry signal) ────┘
                      └──> the beat
```

- **In your DAW**, set the record track's monitoring to **Off**. It records the clean input.
- **ESEC** sends the processed voice to the output pair you pick and leaves every other output silent.
- Send the beat from your DAW to the **same output pair**. macOS mixes the two.
- Turn off the interface's own **direct monitoring** (the Direct Monitor button on a Scarlett, the monitor mix in Audient's iD app, and so on), or the singer hears the dry voice too.
- Make sure the headphone jack plays that output pair (on small interfaces it's usually outputs 1–2).

## Using it

The window shows the voice's path from top to bottom:

1. **Input**: the **Microphone** is the interface input the singer is on. For a stereo source, such as a keyboard's L/R outputs, switch **Channels** to **Stereo** and pick the **Left** and **Right** inputs (inputs 3 and 4, say). In Mono, the one input is sent to both ears.
2. **Plugin Chain**: click **Add Plugin** and pick from the list (type to search). The voice goes through the plugins from top to bottom.
   - Click a plugin to open its window. Drag it up or down to move it (or use its **⋯** menu).
   - The switch turns a plugin off without removing it.
   - Click the **☆** next to a plugin in the list to make it a favorite. Favorites are listed at the top.
3. **Headphones**: the **Output** pair that feeds the headphones, and the singer's **Volume** (double-click the number to reset it to 0 dB).

**Mute:** the big button at the bottom, **⌥⌘M**, or one click on the **headphones icon in the menu bar** (it turns red while muted). Only ESEC's sound is muted; the beat keeps playing. Right-click the menu bar icon for Show and Quit. If you use a menu bar manager (Thaw, Ice, Bartender), the icon may start out in its hidden section: drag it into view once.

**Chains:** the menu at the top left (or ⌘S / ⇧⌘S / ⌘N) saves the current chain under a name, loads a saved one, or starts a new one. The chain you're using is always kept for next time.

**Settings** (⌘,): the interface, sample rate (must match your DAW's, because the interface is shared) and buffer size (start at 32 or 64, go lower if the dropout count stays at 0). The Plugins tab rescans and lists the plugins that were skipped.

The badge at the top shows the round-trip latency: interface, buffer and plugins together. Most of it is usually the interface's own converters and USB, which no software can remove; the badge's details show the parts. Under about 8 ms feels instant to most singers. The dot turns red for a few seconds after a dropout.

### Plugin tips

- Use **zero-latency** plugins. The latency each plugin adds is shown under its name.
- Auto-Tune: use its **Low Latency** mode. The other modes add lookahead (tens of milliseconds).
- Avoid linear-phase EQs and lookahead limiters in the monitor chain.

Plugins that don't make sense on a live voice are never loaded or listed: Melodyne, VocAlign, Revoice, RePitch, ARA bridges, SpectraLayers, Auto-Align, Waves Nx and Head Tracker, Ambisonics and Dolby Atmos tools (see `isSkipped` in `Source/PluginScanning.cpp`). Plugins are checked one at a time in a separate helper process, so one that crashes or hangs during the scan is skipped instead of taking ESEC down. Skipped plugins are listed in **Settings › Plugins**.

Settings, favorites and the current chain are in `~/Library/Application Support/ESEC/`, saved chains in its `Chains` folder.

## Building from source

Needs macOS 13+ on Apple silicon, the Command Line Tools (`xcode-select --install`, which includes Swift), CMake and Ninja (`brew install cmake ninja`). No Xcode needed.

```bash
git clone --recursive https://github.com/megadummitick/ESEC.git
cd ESEC
./build.sh
```

The app ends up in `build/ESEC.app`. (Already cloned without `--recursive`? Run `git submodule update --init` for JUCE.)

How it fits together:

- `App/Sources/`: the SwiftUI app (window, plugin picker, settings, menu bar item, updater).
- `Source/`: the C++ engine, built with [JUCE](https://juce.com) as `libESECCore.a`. The app talks to it through the small C interface in `Source/ESECCore.h`. `Host.cpp` owns the audio device, plugin chain, scanning and saving; `MonitorEngine.cpp` is the audio callback.
- `Source/ScannerMain.cpp`: the hidden helper (`ESEC.app/Contents/Helpers/ESEC Scanner.app`) that checks plugins during a scan.
- `Tools/make-icon.swift` draws the icon; `Tools/update-signing.swift` makes and uses the update signing key.

Tests (headless, no audio device needed for the first two):

```bash
./build/CoreTest                                    # chain editing, favorites, saving and loading chains
./build/EngineTest_artefacts/Release/EngineTest     # routing, gain, mute, plugin hosting, bypass
./build/ScanTest_artefacts/Release/ScanTest         # scans every installed plugin with ESEC's scanner
```

Local builds are signed ad hoc, so macOS asks for microphone access again after each rebuild.

### Releasing (maintainers)

1. Put the new version in `VERSION`, commit and push.
2. Run `./release.sh "What changed"`.

It builds the app, makes `ESEC-x.y.z.dmg`, signs `ESEC.zip` with the private key in `~/.esec/update-signing-key` (never commit it), writes `update.json`, and publishes the GitHub release. Installed copies then offer the update. `./release.sh --dry-run "notes"` builds everything without publishing.

## Known limits

- One input (mono, or a stereo pair), one output pair, one chain at a time. No separate cue mixes yet.
- Apple silicon only.
- Monitoring runs on the Mac's CPU, so if the whole computer stalls, the monitor stalls too. DSP consoles don't have that problem.
- Mac only. On Windows, ASIO drivers usually allow just one app at a time with one buffer size.

## License

ESEC's own code is under the [MIT License](LICENSE).

ESEC is built with [JUCE](https://github.com/juce-framework/JUCE), which is licensed under the AGPLv3 (or a commercial license). The ESEC app as distributed in the releases includes JUCE, so the app as a whole is under the terms of the AGPLv3; its complete source is this repository plus JUCE. See [NOTICE.md](NOTICE.md).

AU, VST3 and plugin names are trademarks of their owners. ESEC isn't affiliated with Audient, Focusrite, Antares or any other company mentioned here.
