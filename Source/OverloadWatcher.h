#pragma once

#include <juce_core/juce_core.h>
#include <CoreAudio/CoreAudio.h>
#include <atomic>

/*  Counts this app's audio dropouts on a Core Audio device.

    macOS sends kAudioDeviceProcessorOverload to the process whose audio callback
    missed its deadline, so this counts *our* dropouts, not Ableton's.
    (JUCE 9.0.7's own AudioIODevice::getXRunCount() always returns -1 on macOS.)
*/
class OverloadWatcher
{
public:
    ~OverloadWatcher() { detach(); }

    /** Starts watching the device with this name. Detaches from any previous device. */
    void attach (const juce::String& deviceName)
    {
        detach();
        overloads = 0;
        deviceId = findDevice (deviceName);

        if (deviceId != kAudioObjectUnknown)
            AudioObjectAddPropertyListener (deviceId, &address(), &onOverload, this);
    }

    void detach()
    {
        if (deviceId != kAudioObjectUnknown)
            AudioObjectRemovePropertyListener (deviceId, &address(), &onOverload, this);

        deviceId = kAudioObjectUnknown;
    }

    void reset()           { overloads = 0; }
    int getCount() const   { return overloads.load(); }
    bool isWatching() const { return deviceId != kAudioObjectUnknown; }

private:
    static const AudioObjectPropertyAddress& address()
    {
        static const AudioObjectPropertyAddress a { kAudioDeviceProcessorOverload,
                                                    kAudioObjectPropertyScopeGlobal,
                                                    kAudioObjectPropertyElementMain };
        return a;
    }

    static OSStatus onOverload (AudioObjectID, UInt32, const AudioObjectPropertyAddress*, void* context)
    {
        ++static_cast<OverloadWatcher*> (context)->overloads;
        return noErr;
    }

    static AudioObjectID findDevice (const juce::String& name)
    {
        AudioObjectPropertyAddress devicesAddress { kAudioHardwarePropertyDevices,
                                                    kAudioObjectPropertyScopeGlobal,
                                                    kAudioObjectPropertyElementMain };
        UInt32 size = 0;

        if (AudioObjectGetPropertyDataSize (kAudioObjectSystemObject, &devicesAddress, 0, nullptr, &size) != noErr)
            return kAudioObjectUnknown;

        juce::HeapBlock<AudioObjectID> ids (size / sizeof (AudioObjectID));

        if (AudioObjectGetPropertyData (kAudioObjectSystemObject, &devicesAddress, 0, nullptr, &size, ids) != noErr)
            return kAudioObjectUnknown;

        for (UInt32 i = 0; i < size / sizeof (AudioObjectID); ++i)
        {
            AudioObjectPropertyAddress nameAddress { kAudioObjectPropertyName,
                                                     kAudioObjectPropertyScopeGlobal,
                                                     kAudioObjectPropertyElementMain };
            CFStringRef cfName = nullptr;
            UInt32 nameSize = sizeof (cfName);

            if (AudioObjectGetPropertyData (ids[i], &nameAddress, 0, nullptr, &nameSize, &cfName) == noErr && cfName != nullptr)
            {
                const auto deviceName = juce::String::fromCFString (cfName);
                CFRelease (cfName);

                if (deviceName == name)
                    return ids[i];
            }
        }

        return kAudioObjectUnknown;
    }

    AudioObjectID deviceId = kAudioObjectUnknown;
    std::atomic<int> overloads { 0 };
};
