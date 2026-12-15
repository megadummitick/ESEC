// Headless test of MonitorEngine: routing, gain, mute, hosting a real AU (Apple's AUDelay), bypass.
// Feeds the engine's audio callback directly with a fake 8-in / 8-out device, so no interface is needed.

#include <juce_audio_utils/juce_audio_utils.h>
#include "../Source/MonitorEngine.h"

using namespace juce;

namespace
{
    constexpr int numIns = 8, numOuts = 8, blockSize = 64;
    constexpr double sampleRate = 48000.0;

    class FakeDevice : public AudioIODevice
    {
    public:
        FakeDevice() : AudioIODevice ("Fake", "Fake") {}
        StringArray getOutputChannelNames() override { return {}; }
        StringArray getInputChannelNames() override  { return {}; }
        Array<double> getAvailableSampleRates() override { return { sampleRate }; }
        Array<int> getAvailableBufferSizes() override { return { blockSize }; }
        int getDefaultBufferSize() override { return blockSize; }
        String open (const BigInteger&, const BigInteger&, double, int) override { return {}; }
        void close() override {}
        bool isOpen() override { return true; }
        void start (AudioIODeviceCallback*) override {}
        void stop() override {}
        bool isPlaying() override { return true; }
        String getLastError() override { return {}; }
        int getCurrentBufferSizeSamples() override { return blockSize; }
        double getCurrentSampleRate() override { return sampleRate; }
        int getCurrentBitDepth() override { return 32; }
        BigInteger getActiveOutputChannels() const override { return {}; }
        BigInteger getActiveInputChannels() const override { return {}; }
        int getOutputLatencyInSamples() override { return 0; }
        int getInputLatencyInSamples() override { return 0; }
    };

    int failures = 0;

    void check (bool condition, const String& what)
    {
        std::cout << (condition ? "  PASS  " : "  FAIL  ") << what << std::endl;
        if (! condition) ++failures;
    }

    /** Runs `numBlocks` blocks of a 440 Hz sine on input channel `inCh`; returns the outputs of the last block. */
    AudioBuffer<float> lastInput;

    AudioBuffer<float> run (MonitorEngine& engine, int inCh, int numBlocks)
    {
        AudioBuffer<float> in (numIns, blockSize), out (numOuts, blockSize);
        static int64 phase = 0;

        for (int b = 0; b < numBlocks; ++b)
        {
            in.clear();
            for (int i = 0; i < blockSize; ++i)
                in.setSample (inCh, i, 0.5f * std::sin (MathConstants<float>::twoPi * 440.0f * (float) (phase++) / (float) sampleRate));

            out.clear();
            engine.audioDeviceIOCallbackWithContext (in.getArrayOfReadPointers(), numIns,
                                                     out.getArrayOfWritePointers(), numOuts, blockSize, {});
        }

        lastInput = in;
        return out;
    }

    float rms (const AudioBuffer<float>& b, int ch) { return b.getRMSLevel (ch, 0, b.getNumSamples()); }

    /** Output level relative to the input of the same block. */
    float gainOf (const AudioBuffer<float>& out, int outCh, int inCh) { return rms (out, outCh) / rms (lastInput, inCh); }
}

int main()
{
    ScopedJuceInitialiser_GUI juce;
    MonitorEngine engine;
    FakeDevice device;
    engine.audioDeviceAboutToStart (&device);

    std::cout << "Routing and gain" << std::endl;
    engine.inputChannel = 2;       // "Input 3"
    engine.outputChannelLeft = 4;  // outputs 5+6

    auto out = run (engine, 2, 10);
    check (std::abs (gainOf (out, 4, 2) - 1.0f) < 0.001f && std::abs (gainOf (out, 5, 2) - 1.0f) < 0.001f, "input 3 reaches outputs 5+6 at unity");

    bool othersSilent = true;
    for (int ch : { 0, 1, 2, 3, 6, 7 })
        othersSilent = othersSilent && out.getMagnitude (ch, 0, blockSize) == 0.0f;
    check (othersSilent, "every other output is silent (so Ableton's audio isn't disturbed)");

    out = run (engine, 0, 10);
    check (out.getMagnitude (4, 0, blockSize) == 0.0f, "a different input channel is ignored");

    engine.gainDb = -6.0f;
    out = run (engine, 2, 100);   // let the 20 ms gain ramp settle
    check (std::abs (gainOf (out, 4, 2) - Decibels::decibelsToGain (-6.0f)) < 0.001f, "Me fader at -6 dB");

    engine.muted = true;
    out = run (engine, 2, 100);
    check (out.getMagnitude (4, 0, blockSize) < 1.0e-6f, "mute");
    engine.muted = false;
    engine.gainDb = 0.0f;
    run (engine, 2, 100);

    std::cout << "Stereo input" << std::endl;
    {
        // Different levels on inputs 3 and 4 (a keyboard's L/R), so the sides can be told apart.
        AudioBuffer<float> in (numIns, blockSize), stereoOut (numOuts, blockSize);
        in.clear();
        for (int i = 0; i < blockSize; ++i)
        {
            in.setSample (2, i, 0.5f);
            in.setSample (3, i, 0.25f);
        }

        auto process = [&]
        {
            stereoOut.clear();
            engine.audioDeviceIOCallbackWithContext (in.getArrayOfReadPointers(), numIns,
                                                     stereoOut.getArrayOfWritePointers(), numOuts, blockSize, {});
        };

        engine.inputChannel = 2;
        engine.inputChannelRight = 3;
        engine.stereoInput = true;
        process();
        check (std::abs (stereoOut.getSample (4, blockSize - 1) - 0.5f) < 0.001f
                 && std::abs (stereoOut.getSample (5, blockSize - 1) - 0.25f) < 0.001f,
               "input 3 goes to the left output, input 4 to the right");

        engine.inputChannelRight = 7;
        for (int i = 0; i < blockSize; ++i) in.setSample (7, i, -0.125f);
        process();
        check (std::abs (stereoOut.getSample (5, blockSize - 1) + 0.125f) < 0.001f, "any two inputs can be paired (3 + 8)");

        engine.inputChannelRight = 99;
        process();
        check (std::abs (stereoOut.getSample (4, blockSize - 1) - 0.5f) < 0.001f && stereoOut.getMagnitude (5, 0, blockSize) == 0.0f,
               "a missing right input leaves only the right side silent");

        engine.stereoInput = false;
        engine.inputChannelRight = 3;
        process();
        check (std::abs (stereoOut.getSample (4, blockSize - 1) - 0.5f) < 0.001f
                 && std::abs (stereoOut.getSample (5, blockSize - 1) - 0.5f) < 0.001f,
               "stereo off: back to the left input on both sides");
    }

    std::cout << "Plugin hosting (Apple AUDelay)" << std::endl;
    AudioUnitPluginFormat format;
    String delayId;

    for (auto& id : format.searchPathsForPlugins ({}, false, false))
        if (id.endsWith (",dely,appl"))
            delayId = id;

    check (delayId.isNotEmpty(), "found AUDelay");

    OwnedArray<PluginDescription> types;
    format.findAllTypesForFile (types, delayId);

    if (types.isEmpty())
    {
        check (false, "describe AUDelay");
        return 1;
    }

    String error;
    AudioPluginFormatManager manager;
    addDefaultFormatsToManager (manager);
    auto instance = manager.createPluginInstance (*types[0], sampleRate, blockSize, error);
    check (instance != nullptr, "instantiate AUDelay " + error);

    if (instance == nullptr)
        return 1;

    check (MonitorEngine::configureBuses (*instance), "AUDelay accepts a stereo/mono layout");
    std::cout << "        layout: " << instance->getTotalNumInputChannels() << " in, " << instance->getTotalNumOutputChannels() << " out" << std::endl;

    check (engine.insertSlot (0) && engine.insertSlot (1), "add two empty slots");
    check (engine.getNumSlots() == 2, "chain has 2 slots");
    out = run (engine, 2, 4);
    check (std::abs (gainOf (out, 4, 2) - 1.0f) < 0.01f, "empty slots pass the voice through dry");

    auto previous = engine.setPlugin (1, std::move (instance));
    check (previous == nullptr, "slot 2 was empty");
    check (engine.getPlugin (1) != nullptr, "AUDelay is live in slot 2");

    // Feed 1.5 s of sine (AUDelay's default time is 1 s), then silence:
    // a delay keeps ringing, a dry path goes silent immediately.
    run (engine, 2, 1125);
    out = run (engine, 7, 4);  // input 8 is silent; engine still listens to input 3, so the chain gets silence
    check (rms (out, 4) > 0.001f, "delay tail is audible after the input stops (plugin is processing)");

    engine.setBypassed (1, true);
    run (engine, 2, 1125);
    out = run (engine, 7, 4);
    check (out.getMagnitude (4, 0, blockSize) == 0.0f, "bypass: no tail, signal goes straight through");
    engine.setBypassed (1, false);

    check (engine.getPluginLatencySamples() >= 0, "latency readout: " + String (engine.getPluginLatencySamples()) + " samples");

    std::cout << "Chain editing" << std::endl;
    auto* delay = engine.getPlugin (1);
    engine.setBypassed (1, true);
    check (engine.insertSlot (0), "insert a slot at the top");
    check (engine.getPlugin (2) == delay && engine.isBypassed (2), "plugin and its bypass shift down one slot");
    engine.moveSlot (2, 0);
    check (engine.getPlugin (0) == delay && engine.isBypassed (0) && engine.getPlugin (2) == nullptr, "move slot 3 to the top");
    engine.setBypassed (0, false);
    run (engine, 2, 1125);
    out = run (engine, 7, 4);
    check (rms (out, 4) > 0.001f, "plugin still processes after being moved");

    auto removedEmpty = engine.removeSlot (1);
    check (removedEmpty == nullptr && engine.getNumSlots() == 2 && engine.getPlugin (0) == delay, "remove an empty slot");

    while (engine.getNumSlots() < MonitorEngine::maxSlots)
        engine.insertSlot (engine.getNumSlots());

    check (! engine.insertSlot (0), "chain stops at " + String (MonitorEngine::maxSlots) + " slots");

    while (engine.getNumSlots() > 1)
        engine.removeSlot (engine.getNumSlots() - 1);

    auto removed = engine.removeSlot (0);
    check (removed.get() == delay && engine.getNumSlots() == 0, "remove the plugin's slot");
    removed.reset();

    engine.audioDeviceStopped();

    std::cout << (failures == 0 ? "\nAll tests passed" : "\nFAILURES: " + std::to_string (failures)) << std::endl;
    return failures == 0 ? 0 : 1;
}
