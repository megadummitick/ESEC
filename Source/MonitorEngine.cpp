#include "MonitorEngine.h"

using namespace juce;

namespace
{
    void storeMax (std::atomic<float>& target, float value)
    {
        auto previous = target.load();
        while (value > previous && ! target.compare_exchange_weak (previous, value)) {}
    }

    float peakOf (const float* data, int numSamples)
    {
        auto range = FloatVectorOperations::findMinAndMax (data, numSamples);
        return jmax (-range.getStart(), range.getEnd());
    }
}

MonitorEngine::~MonitorEngine() = default;

//==============================================================================
bool MonitorEngine::configureBuses (AudioPluginInstance& p)
{
    auto tryLayout = [&p] (const AudioChannelSet& in, const AudioChannelSet& out)
    {
        auto layout = p.getBusesLayout();

        for (int i = 0; i < layout.inputBuses.size(); ++i)
            layout.inputBuses.getReference (i) = (i == 0 ? in : AudioChannelSet::disabled());

        for (int i = 0; i < layout.outputBuses.size(); ++i)
            layout.outputBuses.getReference (i) = (i == 0 ? out : AudioChannelSet::disabled());

        return p.setBusesLayout (layout);
    };

    const auto stereo = AudioChannelSet::stereo();
    const auto mono   = AudioChannelSet::mono();

    if (! (tryLayout (stereo, stereo) || tryLayout (mono, stereo) || tryLayout (mono, mono)))
    {
        // Keep whatever the plugin chose by itself, as long as it fits our buffer.
    }

    return p.getTotalNumOutputChannels() > 0
        && jmax (p.getTotalNumInputChannels(), p.getTotalNumOutputChannels()) <= maxPluginChannels;
}

void MonitorEngine::preparePlugin (AudioPluginInstance& p) const
{
    const auto sr = sampleRate.load();
    const auto bs = blockSize.load();

    p.setNonRealtime (false);
    p.setRateAndBufferSizeDetails (sr, bs);
    p.prepareToPlay (sr, bs);
}

bool MonitorEngine::insertSlot (int index)
{
    const ScopedLock sl (chainLock);
    const int n = numSlots.load();

    if (n >= maxSlots)
        return false;

    index = jlimit (0, n, index);

    for (int i = n; i > index; --i)
    {
        std::swap (slots[(size_t) i], slots[(size_t) i - 1]);
        bypassed[(size_t) i] = bypassed[(size_t) i - 1];
    }

    slots[(size_t) index] = nullptr;
    bypassed[(size_t) index] = false;
    numSlots = n + 1;
    return true;
}

std::unique_ptr<AudioPluginInstance> MonitorEngine::removeSlot (int index)
{
    std::unique_ptr<AudioPluginInstance> removed;

    {
        const ScopedLock sl (chainLock);
        const int n = numSlots.load();

        if (! isPositiveAndBelow (index, n))
            return {};

        removed = std::move (slots[(size_t) index]);

        for (int i = index; i < n - 1; ++i)
        {
            std::swap (slots[(size_t) i], slots[(size_t) i + 1]);
            bypassed[(size_t) i] = bypassed[(size_t) i + 1];
        }

        bypassed[(size_t) n - 1] = false;
        numSlots = n - 1;
    }

    if (removed != nullptr)
        removed->releaseResources();

    return removed;
}

void MonitorEngine::moveSlot (int from, int to)
{
    const ScopedLock sl (chainLock);
    const int n = numSlots.load();

    if (! isPositiveAndBelow (from, n) || ! isPositiveAndBelow (to, n) || from == to)
        return;

    const int step = to > from ? 1 : -1;

    for (int i = from; i != to; i += step)
    {
        std::swap (slots[(size_t) i], slots[(size_t) (i + step)]);
        std::swap (bypassed[(size_t) i], bypassed[(size_t) (i + step)]);
    }
}

std::unique_ptr<AudioPluginInstance> MonitorEngine::setPlugin (int slot, std::unique_ptr<AudioPluginInstance> newPlugin)
{
    if (! isPositiveAndBelow (slot, numSlots.load()))
        return newPlugin;

    if (newPlugin != nullptr)
        preparePlugin (*newPlugin);

    {
        const ScopedLock sl (chainLock);
        std::swap (slots[(size_t) slot], newPlugin);
    }

    // Now holds the old plugin. The audio thread can no longer reach it.
    if (newPlugin != nullptr)
        newPlugin->releaseResources();

    return newPlugin;
}

AudioPluginInstance* MonitorEngine::getPlugin (int slot) const
{
    return isPositiveAndBelow (slot, numSlots.load()) ? slots[(size_t) slot].get() : nullptr;
}

void MonitorEngine::setBypassed (int slot, bool shouldBeBypassed)
{
    const ScopedLock sl (chainLock);

    if (isPositiveAndBelow (slot, numSlots.load()))
        bypassed[(size_t) slot] = shouldBeBypassed;
}

bool MonitorEngine::isBypassed (int slot) const
{
    return isPositiveAndBelow (slot, numSlots.load()) && bypassed[(size_t) slot];
}

int MonitorEngine::getPluginLatencySamples() const
{
    int total = 0;

    for (int i = 0; i < numSlots.load(); ++i)
        if (slots[(size_t) i] != nullptr && ! bypassed[(size_t) i])
            total += slots[(size_t) i]->getLatencySamples();

    return total;
}

//==============================================================================
void MonitorEngine::audioDeviceAboutToStart (AudioIODevice* device)
{
    sampleRate = device->getCurrentSampleRate();
    blockSize  = device->getCurrentBufferSizeSamples();

    const ScopedLock sl (chainLock);

    workBuffer.setSize (maxPluginChannels, jmax (blockSize.load(), 4096), false, true, false);
    midi.ensureSize (256);

    smoothedGain.reset (sampleRate.load(), 0.02);
    smoothedGain.setCurrentAndTargetValue (muted ? 0.0f : Decibels::decibelsToGain (gainDb.load()));

    for (auto& p : slots)
        if (p != nullptr)
            preparePlugin (*p);
}

void MonitorEngine::audioDeviceStopped()
{
    const ScopedLock sl (chainLock);

    for (auto& p : slots)
        if (p != nullptr)
            p->releaseResources();
}

void MonitorEngine::audioDeviceIOCallbackWithContext (const float* const* inputChannelData, int numInputChannels,
                                                      float* const* outputChannelData, int numOutputChannels,
                                                      int numSamples, const AudioIODeviceCallbackContext&)
{
    // Some plugins get very slow on denormal numbers (e.g. reverb/compressor tails fading to silence).
    const ScopedNoDenormals noDenormals;

    for (int ch = 0; ch < numOutputChannels; ++ch)
        if (outputChannelData[ch] != nullptr)
            FloatVectorOperations::clear (outputChannelData[ch], numSamples);

    const int inCh = inputChannel.load();
    const int outL = outputChannelLeft.load();
    const int outR = outL + 1;

    if (! isPositiveAndBelow (inCh, numInputChannels) || inputChannelData[inCh] == nullptr
        || numSamples > workBuffer.getNumSamples())
        return;

    const float* sourceL = inputChannelData[inCh];
    const float* sourceR = sourceL;   // mono: dual mono into the work buffer

    if (stereoInput.load())
    {
        const int inR = inputChannelRight.load();

        // A missing right input leaves the right side silent rather than quietly falling back to mono.
        sourceR = isPositiveAndBelow (inR, numInputChannels) ? inputChannelData[inR] : nullptr;
    }

    float inPeak = peakOf (sourceL, numSamples);

    workBuffer.copyFrom (0, 0, sourceL, numSamples);

    if (sourceR != nullptr)
    {
        if (sourceR != sourceL)
            inPeak = jmax (inPeak, peakOf (sourceR, numSamples));

        workBuffer.copyFrom (1, 0, sourceR, numSamples);
    }
    else
    {
        workBuffer.clear (1, 0, numSamples);
    }

    storeMax (inputPeak, inPeak);

    {
        const ScopedTryLock sl (chainLock);

        // Only fails for a moment while a plugin is being swapped in; the voice passes dry then.
        if (sl.isLocked())
        {
            const auto n = (size_t) numSlots.load();

            for (size_t i = 0; i < n; ++i)
            {
                auto* p = slots[i].get();

                if (p == nullptr || bypassed[i])
                    continue;

                const ScopedLock pluginLock (p->getCallbackLock());

                if (p->isSuspended())
                    continue;

                const int numIns  = p->getTotalNumInputChannels();
                const int numOuts = p->getTotalNumOutputChannels();
                const int numChannels = jmax (2, numIns, numOuts);

                for (int ch = 2; ch < numChannels; ++ch)
                    workBuffer.clear (ch, 0, numSamples);

                // A mono-input plugin only reads the left channel: fold the right side in, so a stereo
                // source (or a stereo plugin earlier in the chain) isn't cut to its left half.
                if (numIns == 1)
                {
                    workBuffer.addFrom (0, 0, workBuffer, 1, 0, numSamples);
                    workBuffer.applyGain (0, 0, numSamples, 0.5f);
                }

                AudioBuffer<float> view (workBuffer.getArrayOfWritePointers(), numChannels, numSamples);
                midi.clear();
                p->processBlock (view, midi);

                if (numOuts == 1)
                    workBuffer.copyFrom (1, 0, workBuffer, 0, 0, numSamples);
            }
        }
    }

    smoothedGain.setTargetValue (muted ? 0.0f : Decibels::decibelsToGain (gainDb.load()));

    float* left  = isPositiveAndBelow (outL, numOutputChannels) ? outputChannelData[outL] : nullptr;
    float* right = isPositiveAndBelow (outR, numOutputChannels) ? outputChannelData[outR] : nullptr;

    const float* processedL = workBuffer.getReadPointer (0);
    const float* processedR = workBuffer.getReadPointer (1);
    float peak = 0.0f;

    for (int i = 0; i < numSamples; ++i)
    {
        const float g = smoothedGain.getNextValue();
        const float l = processedL[i] * g;
        const float r = processedR[i] * g;

        if (left != nullptr)  left[i]  = l;
        if (right != nullptr) right[i] = r;

        peak = jmax (peak, std::abs (l), std::abs (r));
    }

    storeMax (outputPeak, peak);
}
