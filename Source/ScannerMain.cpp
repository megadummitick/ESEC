// "ESEC Scanner": the hidden helper app that probes plugins for the main app,
// one at a time, so a plugin that crashes or hangs can't take the main app down. See PluginScanning.h.

#include <juce_gui_basics/juce_gui_basics.h>
#include "PluginScanning.h"

class ScannerApplication final : public juce::JUCEApplication
{
public:
    const juce::String getApplicationName() override    { return "ESEC Scanner"; }
    const juce::String getApplicationVersion() override { return "1.0"; }
    bool moreThanOneInstanceAllowed() override          { return true; }

    void initialise (const juce::String& commandLine) override
    {
        worker = PluginScanning::startWorkerIfRequested (commandLine);

        if (worker == nullptr)
            quit();   // only ever started by the main app
    }

    void shutdown() override   { worker = nullptr; }

private:
    std::unique_ptr<PluginScanning::WorkerHandle> worker;
};

START_JUCE_APPLICATION (ScannerApplication)
