#include "Host.h"
#include "PluginScanning.h"

using namespace juce;

namespace
{
    double toMs (int samples, double sampleRate)   { return sampleRate > 0 ? 1000.0 * samples / sampleRate : 0.0; }

    var toVar (const StringArray& a)
    {
        Array<var> v;
        for (auto& s : a) v.add (s);
        return v;
    }
}

//==============================================================================
class Host::EditorWindow final : public DocumentWindow
{
public:
    EditorWindow (const String& title, AudioProcessorEditor* editor, std::function<void()> onCloseIn)
        : DocumentWindow (title, Colours::black, DocumentWindow::closeButton | DocumentWindow::minimiseButton),
          onClose (std::move (onCloseIn))
    {
        setUsingNativeTitleBar (true);
        setContentOwned (editor, true);
        setResizable (editor->isResizable(), false);
        centreWithSize (getWidth(), getHeight());
        setVisible (true);
        toFront (true);
    }

    void closeButtonPressed() override   { if (onClose) onClose(); }

private:
    std::function<void()> onClose;
};

//==============================================================================
// Scans every format on a pool thread, so a cancel reaches the out-of-process scanner (it checks shouldExit()).
class Host::ScanJob final : public ThreadPoolJob
{
public:
    ScanJob (Host& h, WeakReference<Host> w) : ThreadPoolJob ("Plugin scan"), host (h), weakHost (std::move (w)) {}

    JobStatus runJob() override
    {
        auto formats = host.formatManager.getFormats();
        const auto pedal = host.settings->getFile().getSiblingFile ("scan-in-progress.txt");

        for (int i = 0; i < formats.size() && ! shouldExit(); ++i)
        {
            auto* format = formats[i];
            PluginDirectoryScanner scanner (host.knownPlugins, *format, format->getDefaultLocationsToSearch(),
                                            true, pedal, true);

            for (;;)
            {
                {
                    const ScopedLock sl (host.scanNameLock);
                    host.scanCurrentName = format->getNameOfPluginFromIdentifier (scanner.getNextPluginFileThatWillBeScanned());
                }

                String scanned;
                const bool more = scanner.scanNextFile (true, scanned);
                host.scanProgress = ((float) i + scanner.getProgress()) / (float) formats.size();

                if (! more || shouldExit())
                    break;
            }
        }

        MessageManager::callAsync ([w = weakHost] { if (auto* h = w.get()) h->scanFinished(); });
        return jobHasFinished;
    }

private:
    Host& host;
    WeakReference<Host> weakHost;
};

//==============================================================================
/** ESEC used to be called "Audient Terminal". On the first launch after the rename, copy its settings (plugin
    list, skipped plugins, favorites, current chain) and saved chains over. The old folder is left as it was. */
static void migrateFromAudientTerminal (const File& newSettingsFile)
{
    const auto oldFolder = File::getSpecialLocation (File::userApplicationDataDirectory)
                               .getChildFile ("Application Support/Audient Terminal");
    const auto oldSettings = oldFolder.getChildFile ("Audient Terminal.settings");

    if (newSettingsFile.existsAsFile() || ! oldSettings.existsAsFile())
        return;

    newSettingsFile.getParentDirectory().createDirectory();
    oldSettings.copyFileTo (newSettingsFile);

    if (const auto oldChains = oldFolder.getChildFile ("Chains"); oldChains.isDirectory())
        oldChains.copyDirectoryTo (newSettingsFile.getSiblingFile ("Chains"));
}

Host::Host (std::function<void (int)> onChangeIn)
    : onChange (std::move (onChangeIn))
{
    PropertiesFile::Options options;
    options.applicationName     = "ESEC";
    options.filenameSuffix      = ".settings";
    options.folderName          = "ESEC";
    options.osxLibrarySubFolder = "Application Support";

    // Tests point this at a scratch folder so they never touch the real settings.
    const auto testFolder = SystemStats::getEnvironmentVariable ("ESEC_SETTINGS_DIR", {});

    if (testFolder.isEmpty())
        migrateFromAudientTerminal (options.getDefaultFile());

    settings = testFolder.isNotEmpty()
                 ? std::make_unique<PropertiesFile> (File (testFolder).getChildFile ("ESEC.settings"), options)
                 : std::make_unique<PropertiesFile> (options);

    addDefaultFormatsToManager (formatManager);

    if (auto xml = settings->getXmlValue ("knownPlugins"))
        knownPlugins.recreateFromXml (*xml);

    knownPlugins.setCustomScanner (std::make_unique<PluginScanning::OutOfProcessScanner> (getScanWorker()));
    knownPlugins.addChangeListener (this);

    favorites.addLines (settings->getValue ("favorites"));
    favorites.removeEmptyStrings();
    chainName = settings->getValue ("chainName");

    engine.inputChannel      = settings->getIntValue ("inputChannel", 0);
    engine.stereoInput       = settings->getBoolValue ("stereoInput", false);
    engine.inputChannelRight = settings->getIntValue ("inputRight", engine.inputChannel.load() + 1);
    engine.outputChannelLeft = settings->getIntValue ("outputLeft", 0);
    engine.gainDb            = (float) settings->getDoubleValue ("gainDb", 0.0);
    engine.muted             = settings->getBoolValue ("muted", false);

    startTimerHz (2);

    // First launch: find the plugins without being asked.
    if (knownPlugins.getNumTypes() == 0)
        startScan (false);
}

Host::~Host()
{
    scanPool.removeAllJobs (true, 10000);
    stopTimer();
    cancelPendingUpdate();
    knownPlugins.removeChangeListener (this);

    if (audioStarted)
    {
        saveSettings();
        saveChainToSettings();
        deviceManager.removeChangeListener (this);
    }

    editors.clear();
    deviceManager.removeAudioCallback (&engine);
    deviceManager.closeAudioDevice();

    while (engine.getNumSlots() > 0)
        engine.removeSlot (engine.getNumSlots() - 1);

    masterReference.clear();
}

//==============================================================================
void Host::startAudio()
{
    if (audioStarted)
        return;

    // Tests run the whole host without opening an audio device.
    if (SystemStats::getEnvironmentVariable ("ESEC_NO_AUDIO", {}).isNotEmpty())
    {
        audioStarted = true;

        if (auto chain = settings->getXmlValue ("chain"))
            restoreChainXml (*chain);

        notify (stateChanged);
        return;
    }

    auto saved = settings->getXmlValue ("devices");

    // First run: the system's default interface. After that, whatever was picked in Settings.
    lastError = deviceManager.initialise (64, 64, saved.get(), true, {}, nullptr);

    if (saved == nullptr)
    {
        auto setup = deviceManager.getAudioDeviceSetup();
        setup.bufferSize = 64;
        deviceManager.setAudioDeviceSetup (setup, true);
    }

    enableAllDeviceChannels();
    attachOverloadWatcher();

    deviceManager.addAudioCallback (&engine);
    deviceManager.addChangeListener (this);
    audioStarted = true;

    if (auto chain = settings->getXmlValue ("chain"))
        restoreChainXml (*chain);

    notify (stateChanged);
}

void Host::enableAllDeviceChannels()
{
    auto* device = deviceManager.getCurrentAudioDevice();

    if (device == nullptr)
        return;

    BigInteger ins, outs;
    ins.setRange (0, device->getInputChannelNames().size(), true);
    outs.setRange (0, device->getOutputChannelNames().size(), true);

    auto setup = deviceManager.getAudioDeviceSetup();

    if (setup.inputChannels == ins && setup.outputChannels == outs
        && ! setup.useDefaultInputChannels && ! setup.useDefaultOutputChannels)
        return;

    setup.inputChannels  = ins;
    setup.outputChannels = outs;
    setup.useDefaultInputChannels  = false;
    setup.useDefaultOutputChannels = false;
    deviceManager.setAudioDeviceSetup (setup, true);
}

void Host::attachOverloadWatcher()
{
    auto* device = deviceManager.getCurrentAudioDevice();
    const auto name = device != nullptr ? device->getName() : String();

    if (name != watchedDeviceName)
    {
        watchedDeviceName = name;

        if (name.isNotEmpty())
            overloadWatcher.attach (name);
        else
            overloadWatcher.detach();
    }

    // Keep the channel choices valid for this device.
    if (device != nullptr)
    {
        const int numInputs = device->getInputChannelNames().size();

        if (! isPositiveAndBelow (engine.inputChannel.load(), numInputs))
            engine.inputChannel = 0;

        if (! isPositiveAndBelow (engine.inputChannelRight.load(), numInputs))
            engine.inputChannelRight = jmin (engine.inputChannel.load() + 1, numInputs - 1);

        if (engine.outputChannelLeft.load() + 1 >= device->getOutputChannelNames().size())
            engine.outputChannelLeft = 0;
    }
}

//==============================================================================
void Host::notify (int what)
{
    if ((what & stateChanged) != 0)
        chainDirty = true;   // cheap to over-mark: the timer writes the chain at most twice a second

    pendingChanges |= what;
    triggerAsyncUpdate();   // several changes in a row reach the UI as one
}

void Host::handleAsyncUpdate()
{
    const auto what = std::exchange (pendingChanges, 0);

    if (what != 0 && onChange)
        onChange (what);
}

void Host::changeListenerCallback (ChangeBroadcaster* source)
{
    if (source == &knownPlugins)
    {
        if (auto xml = knownPlugins.createXml())
            settings->setValue ("knownPlugins", xml.get());

        notify (pluginsChanged | stateChanged);
        return;
    }

    // Device changed: unplugged, sample rate changed by another app, etc.
    enableAllDeviceChannels();
    attachOverloadWatcher();
    notify (stateChanged);
}

void Host::timerCallback()
{
    // Write the chain (with every plugin's settings) after changes, and once a minute for knob tweaks.
    if ((chainDirty && ! scanning) || ++autosaveTicks >= 120)
    {
        chainDirty = false;
        autosaveTicks = 0;
        saveChainToSettings();
    }

    settings->saveIfNeeded();   // gain/mute/device changes are written here, not on every slider move

    if (scanning)
        notify (stateChanged);

    // Plugins can change their latency at any time (e.g. switching Auto-Tune modes).
    std::vector<int> latencies;

    for (int i = 0; i < engine.getNumSlots(); ++i)
        latencies.push_back (engine.getPlugin (i) != nullptr ? engine.getPlugin (i)->getLatencySamples() : 0);

    if (latencies != lastLatencies)
    {
        lastLatencies = std::move (latencies);
        notify (stateChanged);
    }
}

//==============================================================================
String Host::getStateJson() const
{
    auto root = new DynamicObject();
    var rootVar (root);

    auto* device = deviceManager.getCurrentAudioDevice();
    const double sr = device != nullptr ? device->getCurrentSampleRate() : engine.getSampleRate();

    root->setProperty ("audioStarted", audioStarted);
    root->setProperty ("error", lastError);

    StringArray deviceNames;

    if (auto* type = deviceManager.getCurrentDeviceTypeObject())
    {
        const auto inputs = type->getDeviceNames (true);

        for (auto& name : type->getDeviceNames (false))
            if (inputs.contains (name))
                deviceNames.add (name);
    }

    root->setProperty ("devices", toVar (deviceNames));
    root->setProperty ("device", device != nullptr ? device->getName() : String());

    Array<var> rates, sizes, inputs, outputs;

    if (device != nullptr)
    {
        for (auto r : device->getAvailableSampleRates())   rates.add (r);
        for (auto s : device->getAvailableBufferSizes())   sizes.add (s);

        for (auto& n : device->getInputChannelNames())
            inputs.add (n);

        const auto outNames = device->getOutputChannelNames();

        for (int i = 0; i + 1 < outNames.size(); i += 2)
        {
            auto o = new DynamicObject();
            o->setProperty ("left", i);
            o->setProperty ("names", outNames[i] + " / " + outNames[i + 1]);
            outputs.add (var (o));
        }
    }

    root->setProperty ("sampleRate", sr);
    root->setProperty ("sampleRates", rates);
    root->setProperty ("bufferSize", device != nullptr ? device->getCurrentBufferSizeSamples() : 0);
    root->setProperty ("bufferSizes", sizes);
    root->setProperty ("inputs", inputs);
    root->setProperty ("inputChannel", engine.inputChannel.load());
    root->setProperty ("stereoInput", engine.stereoInput.load());
    root->setProperty ("inputRight", engine.inputChannelRight.load());
    root->setProperty ("outputs", outputs);
    root->setProperty ("outputLeft", engine.outputChannelLeft.load());
    root->setProperty ("gainDb", engine.gainDb.load());
    root->setProperty ("muted", engine.muted.load());

    Array<var> slotList;

    for (size_t i = 0; i < slots.size(); ++i)
    {
        const auto& s = slots[i];
        auto o = new DynamicObject();
        auto* plugin = engine.getPlugin ((int) i);

        o->setProperty ("uid", s.uid);
        o->setProperty ("name", s.description.name);
        o->setProperty ("maker", s.description.manufacturerName);
        o->setProperty ("format", s.description.pluginFormatName);
        o->setProperty ("bypassed", engine.isBypassed ((int) i));
        o->setProperty ("loading", s.loading);
        o->setProperty ("error", s.error);
        o->setProperty ("latencyMs", plugin != nullptr ? toMs (plugin->getLatencySamples(), sr) : 0.0);
        o->setProperty ("editorOpen", editors.count (s.uid) > 0);
        slotList.add (var (o));
    }

    root->setProperty ("slots", slotList);
    root->setProperty ("maxSlots", MonitorEngine::maxSlots);
    root->setProperty ("chainName", chainName);
    root->setProperty ("chains", toVar (getSavedChainNames()));

    auto scan = new DynamicObject();
    scan->setProperty ("running", scanning.load());
    scan->setProperty ("progress", scanProgress.load());

    {
        const ScopedLock sl (scanNameLock);
        scan->setProperty ("current", scanCurrentName);
    }

    int effects = 0;

    for (auto& d : knownPlugins.getTypes())
        if (! d.isInstrument && ! PluginScanning::isSkipped (d.name))
            ++effects;

    scan->setProperty ("effectCount", effects);

    StringArray skipped;

    for (auto& id : knownPlugins.getBlacklistedFiles())
    {
        String name;

        for (auto* f : formatManager.getFormats())
            if (f->fileMightContainThisPluginType (id))
                name = f->getNameOfPluginFromIdentifier (id);

        skipped.add (name.isNotEmpty() ? name : File::createFileWithoutCheckingPath (id).getFileNameWithoutExtension());
    }

    skipped.sortNatural();
    scan->setProperty ("skipped", toVar (skipped));
    root->setProperty ("scan", var (scan));

    return JSON::toString (rootVar, true);
}

String Host::getPluginsJson() const
{
    // One entry per plugin: when both an AU and a VST3 exist, show the AU.
    std::map<String, PluginDescription> unique;

    for (auto& d : knownPlugins.getTypes())
    {
        if (d.isInstrument || PluginScanning::isSkipped (d.name))
            continue;

        const auto key = d.manufacturerName.toLowerCase().trim() + "|" + d.name.toLowerCase().trim();
        auto it = unique.find (key);

        if (it == unique.end() || (d.pluginFormatName == "AudioUnit" && it->second.pluginFormatName != "AudioUnit"))
            unique[key] = d;
    }

    Array<var> list;

    for (auto& [key, d] : unique)
    {
        auto o = new DynamicObject();
        const auto id = d.createIdentifierString();
        o->setProperty ("id", id);
        o->setProperty ("name", d.name);
        o->setProperty ("maker", d.manufacturerName.isNotEmpty() ? d.manufacturerName : String ("Other"));
        o->setProperty ("format", d.pluginFormatName == "AudioUnit" ? String ("AU") : d.pluginFormatName);
        o->setProperty ("category", d.category);
        o->setProperty ("favorite", favorites.contains (id));
        list.add (var (o));
    }

    return JSON::toString (var (list), true);
}

Host::Meters Host::getMeters()
{
    Meters m;
    m.inputPeak  = engine.takeInputPeak();
    m.outputPeak = engine.takeOutputPeak();

    auto* device = deviceManager.getCurrentAudioDevice();

    if (device == nullptr || ! device->isPlaying())
        return m;

    const double sr = device->getCurrentSampleRate();
    const int pluginLatency = engine.getPluginLatencySamples();

    m.running = true;
    m.pluginLatencyMs = toMs (pluginLatency, sr);
    m.roundTripMs = toMs (device->getInputLatencyInSamples() + device->getOutputLatencyInSamples() + pluginLatency, sr);
    m.cpu = (float) deviceManager.getCpuUsage();
    m.dropouts = overloadWatcher.getCount();
    return m;
}

//==============================================================================
void Host::setDevice (const String& name)
{
    auto setup = deviceManager.getAudioDeviceSetup();

    if (name.isEmpty() || (setup.inputDeviceName == name && setup.outputDeviceName == name))
        return;

    setup.inputDeviceName = setup.outputDeviceName = name;
    setup.useDefaultInputChannels = setup.useDefaultOutputChannels = true;
    setup.bufferSize = 64;

    lastError = deviceManager.setAudioDeviceSetup (setup, true);
    enableAllDeviceChannels();
    attachOverloadWatcher();
    saveSettings();
    notify (stateChanged);
}

void Host::setSampleRate (double rate)
{
    auto setup = deviceManager.getAudioDeviceSetup();
    setup.sampleRate = rate;
    lastError = deviceManager.setAudioDeviceSetup (setup, true);
    saveSettings();
    notify (stateChanged);
}

void Host::setBufferSize (int samples)
{
    auto setup = deviceManager.getAudioDeviceSetup();
    setup.bufferSize = samples;
    lastError = deviceManager.setAudioDeviceSetup (setup, true);
    overloadWatcher.reset();   // count dropouts per buffer setting
    saveSettings();
    notify (stateChanged);
}

void Host::setInputChannel (int channel)   { engine.inputChannel = channel; saveSettings(); notify (stateChanged); }
void Host::setInputRight (int channel)     { engine.inputChannelRight = channel; saveSettings(); notify (stateChanged); }

void Host::setStereoInput (bool stereo)
{
    // Switching to stereo with the right side still on the left input (or on nothing) would sound
    // like mono, so start from the pair next to it: inputs 3 and 4, say.
    if (stereo)
    {
        auto* device = deviceManager.getCurrentAudioDevice();
        const int numInputs = device != nullptr ? device->getInputChannelNames().size() : 0;
        const int left = engine.inputChannel.load();
        const int right = engine.inputChannelRight.load();

        if (right == left || ! isPositiveAndBelow (right, numInputs))
            engine.inputChannelRight = left + 1 < numInputs ? left + 1 : jmax (0, left - 1);
    }

    engine.stereoInput = stereo;
    saveSettings();
    notify (stateChanged);
}

void Host::setOutputLeft (int channel)     { engine.outputChannelLeft = channel; saveSettings(); notify (stateChanged); }
void Host::setMuted (bool m)               { engine.muted = m; saveSettings(); notify (stateChanged); }
void Host::resetDropouts()                 { overloadWatcher.reset(); }

void Host::setGainDb (float db)
{
    engine.gainDb = db;
    settings->setValue ("gainDb", (double) db);   // written to disk by the timer
}

void Host::saveSettings()
{
    if (! audioStarted)
        return;   // nothing loaded yet; don't overwrite the saved device setup

    if (auto xml = deviceManager.createStateXml())
        settings->setValue ("devices", xml.get());

    settings->setValue ("inputChannel", engine.inputChannel.load());
    settings->setValue ("stereoInput", engine.stereoInput.load());
    settings->setValue ("inputRight", engine.inputChannelRight.load());
    settings->setValue ("outputLeft", engine.outputChannelLeft.load());
    settings->setValue ("gainDb", (double) engine.gainDb.load());
    settings->setValue ("muted", engine.muted.load());
    settings->setValue ("chainName", chainName);
    settings->setValue ("favorites", favorites.joinIntoString ("\n"));
}

void Host::saveChainToSettings()
{
    if (! audioStarted)
        return;

    if (auto chain = createChainXml())
        settings->setValue ("chain", chain.get());

    settings->saveIfNeeded();
}

//==============================================================================
std::unique_ptr<XmlElement> Host::createChainXml() const
{
    auto chain = std::make_unique<XmlElement> ("CHAIN");

    for (size_t i = 0; i < slots.size(); ++i)
    {
        auto* e = chain->createNewChildElement ("SLOT");
        e->setAttribute ("bypassed", engine.isBypassed ((int) i));

        if (auto* plugin = engine.getPlugin ((int) i); plugin != nullptr && ! slots[i].loading)
        {
            MemoryBlock state;
            plugin->getStateInformation (state);
            e->setAttribute ("state", state.toBase64Encoding());
            e->addChildElement (plugin->getPluginDescription().createXml().release());
        }
        else
        {
            e->addChildElement (slots[i].description.createXml().release());
        }
    }

    return chain;
}

void Host::restoreChainXml (const XmlElement& chain)
{
    clearChain();

    for (auto* e : chain.getChildWithTagNameIterator ("SLOT"))
    {
        auto* descXml = e->getChildByName ("PLUGIN");
        PluginDescription description;

        if (descXml == nullptr || ! description.loadFromXml (*descXml))
            continue;

        if (! engine.insertSlot (engine.getNumSlots()))
            break;

        Slot s;
        s.uid = nextUid++;
        s.description = description;
        slots.push_back (s);

        MemoryBlock state;
        state.fromBase64Encoding (e->getStringAttribute ("state"));
        engine.setBypassed (engine.getNumSlots() - 1, e->getBoolAttribute ("bypassed"));
        loadIntoSlot (s.uid, description, std::move (state), e->getBoolAttribute ("bypassed"));
    }

    notify (stateChanged);
}

void Host::clearChain()
{
    editors.clear();

    while (engine.getNumSlots() > 0)
        engine.removeSlot (engine.getNumSlots() - 1);

    slots.clear();
}

int Host::indexOfUid (int uid) const
{
    for (size_t i = 0; i < slots.size(); ++i)
        if (slots[i].uid == uid)
            return (int) i;

    return -1;
}

std::optional<PluginDescription> Host::findPlugin (const String& pluginId) const
{
    if (auto d = knownPlugins.getTypeForIdentifierString (pluginId))
        return *d;

    return std::nullopt;
}

void Host::loadIntoSlot (int uid, const PluginDescription& description, MemoryBlock savedState, bool bypassed)
{
    const int index = indexOfUid (uid);

    if (index < 0)
        return;

    auto& slot = slots[(size_t) index];
    slot.loading = true;
    slot.error = {};
    slot.description = description;

    WeakReference<Host> weak (this);
    const auto descriptionCopy = description;

    formatManager.createPluginInstanceAsync (description, engine.getSampleRate(), engine.getBlockSize(),
        [weak, uid, descriptionCopy, state = std::move (savedState), bypassed] (std::unique_ptr<AudioPluginInstance> instance, const String& error)
        {
            auto* host = weak.get();

            if (host == nullptr)
                return;

            const int i = host->indexOfUid (uid);

            // Removed, or replaced by another plugin while this one was loading.
            if (i < 0 || ! host->slots[(size_t) i].description.isDuplicateOf (descriptionCopy))
                return;

            auto& s = host->slots[(size_t) i];
            s.loading = false;

            if (instance == nullptr)
            {
                s.error = error.isNotEmpty() ? error : String ("Couldn't load this plugin");
            }
            else if (! MonitorEngine::configureBuses (*instance))
            {
                s.error = "Needs a channel layout this chain can't run (mono or stereo only)";
            }
            else
            {
                if (state.getSize() > 0)
                    instance->setStateInformation (state.getData(), (int) state.getSize());

                host->closeEditor (uid);
                host->engine.setBypassed (i, bypassed);
                host->engine.setPlugin (i, std::move (instance)).reset();
            }

            host->notify (stateChanged);
        });
}

//==============================================================================
void Host::insertPlugin (int index, const String& pluginId)
{
    const auto description = findPlugin (pluginId);

    if (! description || ! audioStarted)
        return;

    index = jlimit (0, (int) slots.size(), index);

    if (! engine.insertSlot (index))
        return;

    Slot s;
    s.uid = nextUid++;
    s.description = *description;
    slots.insert (slots.begin() + index, s);

    loadIntoSlot (s.uid, *description, {}, false);
    notify (stateChanged);
}

void Host::replacePlugin (int index, const String& pluginId)
{
    const auto description = findPlugin (pluginId);

    if (! description || ! isPositiveAndBelow (index, (int) slots.size()))
        return;

    // The old plugin keeps running until the new one is ready, so the voice never drops out.
    loadIntoSlot (slots[(size_t) index].uid, *description, {}, engine.isBypassed (index));
    notify (stateChanged);
}

void Host::removeSlot (int index)
{
    if (! isPositiveAndBelow (index, (int) slots.size()))
        return;

    closeEditor (slots[(size_t) index].uid);
    engine.removeSlot (index).reset();
    slots.erase (slots.begin() + index);
    notify (stateChanged);
}

void Host::moveSlot (int from, int to)
{
    const int n = (int) slots.size();

    if (! isPositiveAndBelow (from, n) || ! isPositiveAndBelow (to, n) || from == to)
        return;

    engine.moveSlot (from, to);
    auto s = slots[(size_t) from];
    slots.erase (slots.begin() + from);
    slots.insert (slots.begin() + to, s);
    notify (stateChanged);
}

void Host::setBypassed (int index, bool b)
{
    engine.setBypassed (index, b);
    notify (stateChanged);
}

void Host::openEditor (int index)
{
    auto* plugin = engine.getPlugin (index);

    if (plugin == nullptr)
        return;

    const int uid = slots[(size_t) index].uid;

    if (auto it = editors.find (uid); it != editors.end())
    {
        it->second->toFront (true);
        return;
    }

    AudioProcessorEditor* editor = plugin->hasEditor() ? plugin->createEditorAndMakeActive() : nullptr;

    if (editor == nullptr)
        editor = new GenericAudioProcessorEditor (*plugin);

    WeakReference<Host> weak (this);

    editors[uid] = std::make_unique<EditorWindow> (plugin->getName(), editor, [weak, uid]
    {
        // Deleting a window from inside its own close callback isn't safe; do it next tick.
        MessageManager::callAsync ([weak, uid] { if (auto* h = weak.get()) h->closeEditor (uid); });
    });

    notify (stateChanged);
}

void Host::closeEditor (int uid)
{
    // Closing a plugin's window also stops its drawing, which is most of the CPU a plugin UI costs.
    if (editors.erase (uid) > 0)
        notify (stateChanged);
}

void Host::setFavorite (const String& pluginId, bool favorite)
{
    if (favorite) favorites.addIfNotAlreadyThere (pluginId);
    else          favorites.removeString (pluginId);

    settings->setValue ("favorites", favorites.joinIntoString ("\n"));
    notify (pluginsChanged);
}

//==============================================================================
File Host::getChainsFolder() const
{
    return settings->getFile().getSiblingFile ("Chains");
}

File Host::getChainFile (const String& name) const
{
    return getChainsFolder().getChildFile (File::createLegalFileName (name.trim()) + ".chain");
}

StringArray Host::getSavedChainNames() const
{
    StringArray names;

    for (auto& f : getChainsFolder().findChildFiles (File::findFiles, false, "*.chain"))
        names.add (f.getFileNameWithoutExtension());

    names.sortNatural();
    return names;
}

void Host::newChain()
{
    clearChain();
    chainName = {};
    saveSettings();
    notify (stateChanged);
}

void Host::saveChain (const String& name)
{
    if (name.trim().isEmpty())
        return;

    getChainsFolder().createDirectory();

    if (auto xml = createChainXml())
    {
        xml->setAttribute ("name", name.trim());

        if (! xml->writeTo (getChainFile (name)))
            lastError = "Couldn't save the chain \"" + name + "\"";
    }

    chainName = getChainFile (name).getFileNameWithoutExtension();
    saveSettings();
    notify (stateChanged);
}

void Host::loadChain (const String& name)
{
    if (auto xml = parseXML (getChainFile (name)))
    {
        restoreChainXml (*xml);
        chainName = getChainFile (name).getFileNameWithoutExtension();
        saveSettings();
        saveChainToSettings();
    }

    notify (stateChanged);
}

void Host::deleteChain (const String& name)
{
    getChainFile (name).moveToTrash();

    if (chainName == getChainFile (name).getFileNameWithoutExtension())
        chainName = {};

    saveSettings();
    notify (stateChanged);
}

void Host::revealChainsFolder()
{
    getChainsFolder().createDirectory();
    getChainsFolder().startAsProcess();
}

//==============================================================================
File Host::getScanWorker() const
{
    return File::getSpecialLocation (File::currentApplicationFile)
               .getChildFile ("Contents/Helpers/ESEC Scanner.app/Contents/MacOS/ESEC Scanner");
}

void Host::startScan (bool rescanEverything)
{
    if (scanning)
        return;

    if (rescanEverything)
        knownPlugins.clear();

    scanning = true;
    scanProgress = 0.0f;
    scanPool.addJob (new ScanJob (*this, WeakReference<Host> (this)), true);
    notify (stateChanged);
}

void Host::cancelScan()
{
    // Interrupts the plugin being probed (the worker is killed) without waiting here.
    scanPool.removeAllJobs (true, 0);
}

void Host::retrySkipped()
{
    knownPlugins.clearBlacklistedFiles();
    startScan (false);
}

void Host::scanFinished()
{
    scanning = false;

    {
        const ScopedLock sl (scanNameLock);
        scanCurrentName = {};
    }

    if (auto xml = knownPlugins.createXml())
        settings->setValue ("knownPlugins", xml.get());

    settings->saveIfNeeded();
    notify (stateChanged | pluginsChanged);
}
