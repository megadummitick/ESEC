// Headless test of plugin scanning, the way the app's "Scan plugins..." window does it:
// AU + VST3 formats from addDefaultFormatsToManager, PluginDirectoryScanner on a background thread
// with async instantiation allowed and a dead-man's-pedal file, message loop running on the main thread.
// Then checks the slot menu (every effect reachable, IDs map back) and, with --load, loads every effect
// the way a slot does (48 kHz / 64 samples, configureBuses, prepare, one block) to see which can run in the chain.
//
// Uses its own plugin list, so it never touches the app's settings.
//   ./build/ScanTest_artefacts/Release/ScanTest [--load]

#include <juce_audio_utils/juce_audio_utils.h>
#include "../Source/MonitorEngine.h"
#include "../Source/PluginScanning.h"
#include <objc/message.h>
#include <objc/runtime.h>

using namespace juce;

namespace
{
    struct ScanThread final : public Thread
    {
        explicit ScanThread (PluginDirectoryScanner& s) : Thread ("scan"), scanner (s) {}

        void run() override
        {
            for (;;)
            {
                String name;
                const auto start = Time::getMillisecondCounterHiRes();
                const bool more = scanner.scanNextFile (true, name);
                const auto ms = Time::getMillisecondCounterHiRes() - start;

                if (name.isNotEmpty())
                {
                    const ScopedLock sl (lock);
                    timings.add ({ name, ms });
                }

                if (! more || threadShouldExit())
                    break;
            }
        }

        struct Timing { String name; double ms; };
        PluginDirectoryScanner& scanner;
        CriticalSection lock;
        Array<Timing> timings;
    };

    int countMenuItems (const PopupMenu& menu, const Array<PluginDescription>& effects, std::set<int>& seen, int& bad)
    {
        int n = 0;

        for (PopupMenu::MenuItemIterator it (menu); it.next();)
        {
            auto& item = it.getItem();

            if (item.subMenu != nullptr)
            {
                n += countMenuItems (*item.subMenu, effects, seen, bad);
                continue;
            }

            if (item.itemID == 0)
                continue;

            ++n;
            const int index = KnownPluginList::getIndexChosenByMenu (effects, item.itemID);

            if (! isPositiveAndBelow (index, effects.size()) || ! seen.insert (index).second)
                ++bad;
        }

        return n;
    }
}

int main (int argc, char** argv)
{
    ScopedJuceInitialiser_GUI gui;

    // A console app has no NSApplication yet; the real app does. Some plugins (iZotope) call NSApplicationLoad
    // from the scan thread, which deadlocks unless the main thread created it first. Match the app.
    reinterpret_cast<id (*) (Class, SEL)> (objc_msgSend) (objc_getClass ("NSApplication"), sel_registerName ("sharedApplication"));
    const bool loadAll = argc > 1 && String (argv[1]) == "--load";

    AudioPluginFormatManager formats;
    addDefaultFormatsToManager (formats);

    KnownPluginList list;
    // Same out-of-process scanner as the app, using the built scanner helper as the worker.
    const auto appBinary = File::getSpecialLocation (File::currentExecutableFile)
                               .getParentDirectory().getParentDirectory().getParentDirectory()
                               .getChildFile ("ESECScanner_artefacts/Release/ESEC Scanner.app/Contents/MacOS/ESEC Scanner");

    if (! appBinary.existsAsFile())
    {
        std::cout << "!! Build the scanner helper first: " << appBinary.getFullPathName() << std::endl;
        return 1;
    }

    const int timeoutMs = SystemStats::getEnvironmentVariable ("SCANTEST_TIMEOUT_MS", "0").getIntValue();
    list.setCustomScanner (timeoutMs > 0 ? std::make_unique<PluginScanning::OutOfProcessScanner> (appBinary, timeoutMs)
                                         : std::make_unique<PluginScanning::OutOfProcessScanner> (appBinary));
    const String onlyMatching = SystemStats::getEnvironmentVariable ("SCANTEST_ONLY", {});
    const String onlyFormat = SystemStats::getEnvironmentVariable ("SCANTEST_FORMAT", {});
    auto pedal = File::getSpecialLocation (File::tempDirectory).getChildFile ("esec-scantest-pedal.txt");
    pedal.deleteFile();

    int failures = 0;
    StringArray slow;

    for (auto* format : formats.getFormats())
    {
        if (onlyFormat.isNotEmpty() && format->getName() != onlyFormat)
            continue;

        std::cout << "== Scanning " << format->getName() << " ("
                  << format->getDefaultLocationsToSearch().toString() << ")" << std::endl;

        const auto start = Time::getMillisecondCounterHiRes();
        PluginDirectoryScanner scanner (list, *format, format->getDefaultLocationsToSearch(), true, pedal, true);

        if (onlyMatching.isNotEmpty())
        {
            StringArray ids;

            for (auto& id : format->searchPathsForPlugins (format->getDefaultLocationsToSearch(), true, false))
                if (id.containsIgnoreCase (onlyMatching))
                    ids.add (id);

            scanner.setFilesOrIdentifiersToScan (ids);
        }
        ScanThread thread (scanner);
        thread.startThread();

        int printed = 0;

        while (thread.isThreadRunning())
        {
            MessageManager::getInstance()->runDispatchLoopUntil (50);

            const ScopedLock sl (thread.lock);

            for (; printed < thread.timings.size(); ++printed)
            {
                auto& t = thread.timings.getReference (printed);
                std::cout << "   " << String (t.ms / 1000.0, 2) << " s  " << t.name << std::endl;

                if (t.ms > 5000.0)
                    slow.add (format->getName() + ": " + t.name + " (" + String (t.ms / 1000.0, 1) + " s)");
            }

            if (Time::getMillisecondCounterHiRes() - start > 15 * 60 * 1000.0)
            {
                std::cout << "!! Scan of " << format->getName() << " took over 15 minutes, giving up" << std::endl;
                thread.signalThreadShouldExit();
                ++failures;
            }
        }

        std::cout << "   " << format->getName() << " done in "
                  << String ((Time::getMillisecondCounterHiRes() - start) / 1000.0, 1) << " s, "
                  << scanner.getFailedFiles().size() << " failed" << std::endl;

        for (auto& f : scanner.getFailedFiles())
            std::cout << "   failed: " << f << std::endl;
    }

    if (pedal.existsAsFile() && pedal.loadFileAsString().trim().isNotEmpty())
    {
        std::cout << "!! Dead-man's pedal still lists: " << pedal.loadFileAsString() << std::endl;
        ++failures;
    }

    Array<PluginDescription> effects;
    int instruments = 0;

    int skippedListed = 0;

    for (auto& d : list.getTypes())
    {
        if (PluginScanning::isSkipped (d.name)) ++skippedListed;

        if (d.isInstrument) ++instruments;
        else                effects.add (d);
    }

    if (skippedListed > 0)
    {
        std::cout << "!! " << skippedListed << " skipped plugins (Melodyne, Nx, ...) still ended up in the list" << std::endl;
        ++failures;
    }

    // Name matching: whole words only.
    for (auto [name, expected] : { std::pair<const char*, bool> { "Melodyne", true }, { "VocAlign 6 Pro AU", true }, { "VocAlign6Pro", true },
                                   { "NX (s)", true }, { "CLA Nx (s)", true }, { "Nx Ambisonics (4->2)", true },
                                   { "ACE Bridge ARA", true }, { "AUSphericalHeadPanner", true },
                                   { "Onyx", false }, { "Auto-Tune Pro", false }, { "FabFilter Pro-C 3", false },
                                   { "Nectar 4", false }, { "Arabesque", false } })
    {
        if (PluginScanning::isSkipped (name) != expected)
        {
            std::cout << "!! isSkipped (\"" << name << "\") should be " << (expected ? "true" : "false") << std::endl;
            ++failures;
        }
    }

    std::cout << "\n== Found " << list.getNumTypes() << " plugin types: " << effects.size() << " effects, "
              << instruments << " instruments, " << list.getBlacklistedFiles().size() << " blacklisted" << std::endl;

    for (auto& b : list.getBlacklistedFiles())
        std::cout << "   blacklisted: " << b << std::endl;

    if (effects.isEmpty())
    {
        std::cout << "!! No effects found" << std::endl;
        ++failures;
    }

    // The slot menu, exactly as choosePluginForSlot builds it.
    PopupMenu menu;
    KnownPluginList::addToMenu (menu, effects, KnownPluginList::sortByManufacturer);
    std::set<int> seen;
    int bad = 0;
    const int items = countMenuItems (menu, effects, seen, bad);

    std::cout << "== Slot menu: " << items << " items for " << effects.size() << " effects, "
              << bad << " bad/duplicate IDs" << std::endl;

    if (items != effects.size() || bad != 0 || (int) seen.size() != effects.size())
    {
        std::cout << "!! Slot menu doesn't map 1:1 onto the effect list" << std::endl;
        ++failures;
    }

    // Survives a save/restore round trip (the app stores the list in its settings file).
    if (auto xml = list.createXml())
    {
        KnownPluginList restored;
        restored.recreateFromXml (*xml);

        if (restored.getNumTypes() != list.getNumTypes())
        {
            std::cout << "!! XML round trip lost plugins" << std::endl;
            ++failures;
        }
    }

    if (! slow.isEmpty())
        std::cout << "\nSlow to scan (over 5 s):\n   " << slow.joinIntoString ("\n   ") << std::endl;

    if (loadAll)
    {
        std::cout << "\n== Loading every effect into a slot (48 kHz, 64 samples)" << std::endl;
        StringArray wontLoad, wrongShape;

        for (auto& d : effects)
        {
            std::unique_ptr<AudioPluginInstance> instance;
            String error;
            bool done = false;

            formats.createPluginInstanceAsync (d, 48000.0, 64, [&] (std::unique_ptr<AudioPluginInstance> p, const String& e)
            {
                instance = std::move (p);
                error = e;
                done = true;
            });

            const auto start = Time::getMillisecondCounterHiRes();

            while (! done && Time::getMillisecondCounterHiRes() - start < 30000.0)
                MessageManager::getInstance()->runDispatchLoopUntil (20);

            const String label = d.manufacturerName + " - " + d.name + " (" + d.pluginFormatName + ")";

            if (instance == nullptr)
            {
                wontLoad.add (label + (done ? ": " + error : String (": timed out")));
                continue;
            }

            if (! MonitorEngine::configureBuses (*instance))
            {
                wrongShape.add (label + " [" + String (instance->getTotalNumInputChannels()) + " in / "
                                + String (instance->getTotalNumOutputChannels()) + " out]");
                continue;
            }

            instance->setRateAndBufferSizeDetails (48000.0, 64);
            instance->prepareToPlay (48000.0, 64);
            AudioBuffer<float> buffer (jmax (2, instance->getTotalNumInputChannels(), instance->getTotalNumOutputChannels()), 64);
            buffer.clear();
            MidiBuffer midi;
            instance->processBlock (buffer, midi);
            instance->releaseResources();

            std::cout << "   ok  " << label << "  [" << instance->getTotalNumInputChannels() << " in / "
                      << instance->getTotalNumOutputChannels() << " out, latency "
                      << instance->getLatencySamples() << " samples]" << std::endl;
        }

        std::cout << "\n" << (effects.size() - wontLoad.size() - wrongShape.size()) << " of " << effects.size()
                  << " effects run in a slot" << std::endl;

        if (! wontLoad.isEmpty())   std::cout << "Won't load:\n   " << wontLoad.joinIntoString ("\n   ") << std::endl;
        if (! wrongShape.isEmpty()) std::cout << "Rejected by the chain (not mono/stereo):\n   " << wrongShape.joinIntoString ("\n   ") << std::endl;
    }

    std::cout << "\n" << (failures == 0 ? "All scan checks passed" : String (failures) + " scan check(s) FAILED") << std::endl;
    return failures == 0 ? 0 : 1;
}
