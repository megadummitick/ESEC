#pragma once

#include <juce_audio_processors/juce_audio_processors.h>

// Out-of-process plugin scanning.
//
// Scanning means loading every plugin, and some of them misbehave when they're probed: on this machine
// Auto-Tune Vocodist (VST3) throws a C++ exception, which silently kills JUCE's scan thread, and Vienna Performer
// (VST3) blocks forever. In-process, either one leaves the scanner window stuck on "Testing: ..." for good,
// and a plugin that crashes takes the whole app down.
//
// So the app relaunches itself as a hidden worker process and asks it to probe one plugin at a time.
// If the worker crashes, throws, or takes longer than the timeout, that plugin is blacklisted (it shows as such
// in the scanner window, where it can be un-blacklisted), the worker is killed and a fresh one carries on.

namespace PluginScanning
{
    // Plugins that make no sense on a live input (offline pitch editors, alignment tools, ARA bridges,
    // head-tracked / surround plugins). Several also pop up windows or launch helper apps when loaded,
    // so they're blacklisted by name before they're ever loaded, and hidden from the slot menu.
    bool isSkipped (const juce::String& pluginName);

    // Command-line marker the worker process is started with.
    bool isWorkerCommandLine (const juce::String& commandLine);

    struct WorkerHandle { virtual ~WorkerHandle() = default; };

    // Runs inside the worker process. Returns nullptr if this process wasn't launched as a worker.
    std::unique_ptr<WorkerHandle> startWorkerIfRequested (const juce::String& commandLine);

    // Used by the app's KnownPluginList. workerExecutable is normally the app's own binary.
    class OutOfProcessScanner final : public juce::KnownPluginList::CustomScanner
    {
    public:
        explicit OutOfProcessScanner (juce::File workerExecutable, int timeoutPerPluginMs = 180000);
        ~OutOfProcessScanner() override;

        bool findPluginTypesFor (juce::AudioPluginFormat&, juce::OwnedArray<juce::PluginDescription>& result,
                                 const juce::String& fileOrIdentifier) override;
        void scanFinished() override;

    private:
        class Worker;

        const juce::File executable;
        const int timeoutMs;
        std::unique_ptr<Worker> worker;
        bool workerUnavailable = false;

        JUCE_DECLARE_NON_COPYABLE (OutOfProcessScanner)
    };
}
