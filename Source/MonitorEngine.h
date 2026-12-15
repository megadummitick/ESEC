#pragma once

#include <juce_audio_utils/juce_audio_utils.h>
#include <array>
#include <atomic>

/*  The realtime part of the app.

    Runs as its own Core Audio client next to Ableton. macOS lets every app pick
    its own buffer size on the same interface, so this one can run at 32-64
    samples while Ableton sits at 1024.

    Signal path (all on the audio thread):
        mono:   one input channel -> dual mono -> slot 1..N (up to 16) -> "Me" gain -> one output pair
        stereo: two input channels (left, right) -> slot 1..N -> "Me" gain -> one output pair

    Every other output channel is written as silence, and Core Audio sums the
    outputs of all apps, so Ableton's beat and this app's voice mix in the
    headphones without either app knowing about the other.
*/
class MonitorEngine : public juce::AudioIODeviceCallback
{
public:
    static constexpr int maxSlots = 16;
    static constexpr int maxPluginChannels = 16;

    MonitorEngine() = default;
    ~MonitorEngine() override;

    //==============================================================================
    // Message thread API. A slot can be empty (no plugin yet, e.g. while one loads).

    int getNumSlots() const   { return numSlots.load(); }

    /** Adds an empty slot at this position. Returns false if the chain is full. */
    bool insertSlot (int index);

    /** Removes a slot and returns its plugin, so the caller can close its editor before destroying it. */
    std::unique_ptr<juce::AudioPluginInstance> removeSlot (int index);

    /** Moves a slot to a new position, shifting the ones in between. */
    void moveSlot (int from, int to);

    /** Puts a plugin in a slot (or clears it when passed nullptr).
        The plugin is prepared before it goes live. Returns the old plugin so the
        caller can destroy it after closing any editor window that shows it. */
    std::unique_ptr<juce::AudioPluginInstance> setPlugin (int slot, std::unique_ptr<juce::AudioPluginInstance>);

    juce::AudioPluginInstance* getPlugin (int slot) const;

    void setBypassed (int slot, bool shouldBeBypassed);
    bool isBypassed (int slot) const;

    /** Device channel index of the mic input (0-based). In stereo mode, the left input. */
    std::atomic<int> inputChannel { 0 };
    /** Stereo mode: inputChannel feeds the left side and inputChannelRight the right side,
        e.g. a keyboard's L/R outputs on inputs 3 and 4. Off: inputChannel is copied to both sides. */
    std::atomic<bool> stereoInput { false };
    /** Device channel index of the right input in stereo mode (0-based). */
    std::atomic<int> inputChannelRight { 1 };
    /** Device channel index of the left channel of the headphone pair (0-based). */
    std::atomic<int> outputChannelLeft { 0 };

    std::atomic<float> gainDb { 0.0f };
    std::atomic<bool> muted { false };

    /** Peak levels since the UI last read them (linear). */
    float takeInputPeak()   { return inputPeak.exchange (0.0f); }
    float takeOutputPeak()  { return outputPeak.exchange (0.0f); }

    /** Sum of the reported latency of every active plugin, in samples. */
    int getPluginLatencySamples() const;

    double getSampleRate() const   { return sampleRate.load(); }
    int getBlockSize() const       { return blockSize.load(); }

    //==============================================================================
    // AudioIODeviceCallback
    void audioDeviceIOCallbackWithContext (const float* const* inputChannelData, int numInputChannels,
                                           float* const* outputChannelData, int numOutputChannels,
                                           int numSamples, const juce::AudioIODeviceCallbackContext&) override;
    void audioDeviceAboutToStart (juce::AudioIODevice*) override;
    void audioDeviceStopped() override;

    /** Tries to give a freshly created plugin a plain stereo (or mono) layout with
        side-chains switched off. Returns false if the plugin can't run in this chain. */
    static bool configureBuses (juce::AudioPluginInstance&);

private:
    void preparePlugin (juce::AudioPluginInstance&) const;

    juce::CriticalSection chainLock;
    std::array<std::unique_ptr<juce::AudioPluginInstance>, maxSlots> slots;
    std::array<bool, maxSlots> bypassed {};   // only changed under chainLock
    std::atomic<int> numSlots { 0 };

    juce::AudioBuffer<float> workBuffer;
    juce::MidiBuffer midi;
    juce::SmoothedValue<float> smoothedGain { 1.0f };

    std::atomic<double> sampleRate { 48000.0 };
    std::atomic<int> blockSize { 64 };
    std::atomic<float> inputPeak { 0.0f }, outputPeak { 0.0f };

    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (MonitorEngine)
};
