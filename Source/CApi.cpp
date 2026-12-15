// The C functions the Swift app calls (see ESECCore.h). Thin wrappers around Host.

#include "ESECCore.h"
#include "Host.h"

using namespace juce;

namespace
{
    std::unique_ptr<Host> host;
    std::string stateJson, pluginsJson;   // keep the returned pointers alive

    String str (const char* s)   { return String::fromUTF8 (s != nullptr ? s : ""); }
}

extern "C"
{

void esec_init (esec_change_callback_flags onChange, void* context)
{
    if (host != nullptr)
        return;

    initialiseJuce_GUI();   // makes the calling (main) thread JUCE's message thread
    host = std::make_unique<Host> ([onChange, context] (int what) { if (onChange) onChange (context, what); });
}

void esec_start_audio (void)    { if (host) host->startAudio(); }

void esec_shutdown (void)
{
    host = nullptr;
    shutdownJuce_GUI();
}

const char* esec_state_json (void)
{
    stateJson = host ? host->getStateJson().toStdString() : "{}";
    return stateJson.c_str();
}

const char* esec_plugins_json (void)
{
    pluginsJson = host ? host->getPluginsJson().toStdString() : "[]";
    return pluginsJson.c_str();
}

esec_meters esec_get_meters (void)
{
    esec_meters out {};

    if (host)
    {
        const auto m = host->getMeters();
        out = { m.inputPeak, m.outputPeak, m.roundTripMs, m.pluginLatencyMs, m.cpu, m.dropouts, m.running ? 1 : 0 };
    }

    return out;
}

void esec_set_device (const char* name)        { if (host) host->setDevice (str (name)); }
void esec_set_sample_rate (double rate)        { if (host) host->setSampleRate (rate); }
void esec_set_buffer_size (int samples)        { if (host) host->setBufferSize (samples); }
void esec_set_input_channel (int channel)      { if (host) host->setInputChannel (channel); }
void esec_set_stereo_input (int stereo)        { if (host) host->setStereoInput (stereo != 0); }
void esec_set_input_right (int channel)        { if (host) host->setInputRight (channel); }
void esec_set_output_left (int channel)        { if (host) host->setOutputLeft (channel); }
void esec_set_gain_db (float db)               { if (host) host->setGainDb (db); }
void esec_set_muted (int muted)                { if (host) host->setMuted (muted != 0); }
void esec_reset_dropouts (void)                { if (host) host->resetDropouts(); }

void esec_insert_plugin (int index, const char* id)   { if (host) host->insertPlugin (index, str (id)); }
void esec_replace_plugin (int index, const char* id)  { if (host) host->replacePlugin (index, str (id)); }
void esec_remove_slot (int index)                     { if (host) host->removeSlot (index); }
void esec_move_slot (int from, int to)                { if (host) host->moveSlot (from, to); }
void esec_set_bypassed (int index, int bypassed)      { if (host) host->setBypassed (index, bypassed != 0); }
void esec_open_editor (int index)                     { if (host) host->openEditor (index); }

void esec_set_favorite (const char* id, int favorite) { if (host) host->setFavorite (str (id), favorite != 0); }

void esec_new_chain (void)                    { if (host) host->newChain(); }
void esec_save_chain (const char* name)       { if (host) host->saveChain (str (name)); }
void esec_load_chain (const char* name)       { if (host) host->loadChain (str (name)); }
void esec_delete_chain (const char* name)     { if (host) host->deleteChain (str (name)); }
void esec_reveal_chains_folder (void)         { if (host) host->revealChainsFolder(); }

void esec_start_scan (int everything)         { if (host) host->startScan (everything != 0); }
void esec_cancel_scan (void)                  { if (host) host->cancelScan(); }
void esec_retry_skipped (void)                { if (host) host->retrySkipped(); }

}
