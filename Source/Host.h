#pragma once

#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_audio_devices/juce_audio_devices.h>
#include "MonitorEngine.h"
#include "OverloadWatcher.h"
#include <map>
#include <optional>

/*  Everything behind the Swift UI: the audio device, the engine, the plugin chain and its editor
    windows, saved chains, favorites and plugin scanning. Lives on the main (message) thread.
*/
class Host final : private juce::ChangeListener,
                   private juce::Timer,
                   private juce::AsyncUpdater
{
public:
    enum Change { stateChanged = 1, pluginsChanged = 2 };

    explicit Host (std::function<void (int what)> onChange);
    ~Host() override;

    void startAudio();

    juce::String getStateJson() const;
    juce::String getPluginsJson() const;

    struct Meters
    {
        float inputPeak = 0, outputPeak = 0;
        double roundTripMs = 0, pluginLatencyMs = 0;
        float cpu = 0;
        int dropouts = 0;
        bool running = false;
    };

    Meters getMeters();

    // Audio setup
    void setDevice (const juce::String& name);
    void setSampleRate (double);
    void setBufferSize (int);
    void setInputChannel (int);
    void setStereoInput (bool);
    void setInputRight (int);
    void setOutputLeft (int);
    void setGainDb (float);
    void setMuted (bool);
    void resetDropouts();

    // Chain
    void insertPlugin (int index, const juce::String& pluginId);
    void replacePlugin (int index, const juce::String& pluginId);
    void removeSlot (int index);
    void moveSlot (int from, int to);
    void setBypassed (int index, bool);
    void openEditor (int index);

    void setFavorite (const juce::String& pluginId, bool);

    // Saved chains
    void newChain();
    void saveChain (const juce::String& name);
    void loadChain (const juce::String& name);
    void deleteChain (const juce::String& name);
    void revealChainsFolder();

    // Scanning
    void startScan (bool rescanEverything);
    void cancelScan();
    void retrySkipped();

private:
    struct Slot
    {
        int uid = 0;
        juce::PluginDescription description;
        bool loading = false;
        juce::String error;
    };

    class EditorWindow;
    class ScanJob;

    std::function<void (int)> onChange;
    int pendingChanges = 0;

    std::unique_ptr<juce::PropertiesFile> settings;
    juce::AudioDeviceManager deviceManager;
    juce::AudioPluginFormatManager formatManager;
    juce::KnownPluginList knownPlugins;
    MonitorEngine engine;
    OverloadWatcher overloadWatcher;
    juce::String watchedDeviceName;

    std::vector<Slot> slots;   // same order as the engine's slots
    int nextUid = 1;
    std::map<int, std::unique_ptr<EditorWindow>> editors;   // by slot uid
    std::vector<int> lastLatencies;

    juce::StringArray favorites;
    juce::String chainName;
    bool audioStarted = false;
    juce::String lastError;
    bool chainDirty = false;
    int autosaveTicks = 0;

    juce::ThreadPool scanPool { juce::ThreadPoolOptions{}.withThreadName ("Plugin scan").withNumberOfThreads (1) };
    std::atomic<bool> scanning { false };
    std::atomic<float> scanProgress { 0.0f };
    juce::CriticalSection scanNameLock;
    juce::String scanCurrentName;

    void notify (int what);
    void handleAsyncUpdate() override;
    void changeListenerCallback (juce::ChangeBroadcaster*) override;
    void timerCallback() override;

    void enableAllDeviceChannels();
    void attachOverloadWatcher();
    void saveSettings();
    void saveChainToSettings();

    std::unique_ptr<juce::XmlElement> createChainXml() const;
    void restoreChainXml (const juce::XmlElement&);
    void clearChain();

    int indexOfUid (int uid) const;
    void loadIntoSlot (int uid, const juce::PluginDescription&, juce::MemoryBlock state, bool bypassed);
    void closeEditor (int uid);
    std::optional<juce::PluginDescription> findPlugin (const juce::String& pluginId) const;

    juce::File getChainsFolder() const;
    juce::File getChainFile (const juce::String& name) const;
    juce::StringArray getSavedChainNames() const;

    juce::File getScanWorker() const;
    void scanFinished();

    JUCE_DECLARE_WEAK_REFERENCEABLE (Host)
    JUCE_DECLARE_NON_COPYABLE (Host)
};
