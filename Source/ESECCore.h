/*  C interface between the Swift app and the C++ engine (JUCE).

    Every function must be called on the main thread. esec_init() first, esec_shutdown() last.
    Whenever something the UI shows has changed (chain, devices, plugin list, scan progress...),
    the change callback runs on the main thread; the UI then reads esec_state_json() / esec_plugins_json().
    Levels and the status line change all the time, so they are read with esec_get_meters() instead.
*/
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/** what: bit 1 = state (esec_state_json) changed, bit 2 = plugin list (esec_plugins_json) changed. */
typedef void (*esec_change_callback_flags) (void* context, int what);

/** Starts JUCE, loads settings and the plugin list. Doesn't open the audio device yet. */
void esec_init (esec_change_callback_flags onChange, void* context);

/** Opens the audio device and restores the last chain. Call once mic access has been answered. */
void esec_start_audio (void);

/** Saves everything, closes plugin windows, stops audio and shuts JUCE down. */
void esec_shutdown (void);

/** JSON snapshots, UTF-8. The pointer stays valid until the next call of the same function. */
const char* esec_state_json (void);
const char* esec_plugins_json (void);

typedef struct
{
    float inputPeak;        // linear, highest since the last call
    float outputPeak;       // linear, highest since the last call
    double roundTripMs;     // interface in + out + plugin latency
    double pluginLatencyMs;
    float cpu;              // 0..1, share of the audio deadline used
    int dropouts;           // since the device / buffer size last changed
    int running;            // audio is running
} esec_meters;

esec_meters esec_get_meters (void);

// Audio setup
void esec_set_device (const char* name);
void esec_set_sample_rate (double rate);
void esec_set_buffer_size (int samples);
void esec_set_input_channel (int channel);      // 0-based device channel (the left one in stereo)
void esec_set_stereo_input (int stereo);        // 1: two inputs, left and right; 0: one input on both sides
void esec_set_input_right (int channel);        // 0-based, right input in stereo
void esec_set_output_left (int channel);        // 0-based, left channel of the pair
void esec_set_gain_db (float db);
void esec_set_muted (int muted);
void esec_reset_dropouts (void);

// Chain. Slots are addressed by position; the state JSON also gives each slot a stable "uid".
void esec_insert_plugin (int index, const char* pluginId);   // pluginId from esec_plugins_json
void esec_replace_plugin (int index, const char* pluginId);
void esec_remove_slot (int index);
void esec_move_slot (int from, int to);
void esec_set_bypassed (int index, int bypassed);
void esec_open_editor (int index);

// Favorite plugins
void esec_set_favorite (const char* pluginId, int favorite);

// Saved chains (stored with every plugin's settings)
void esec_new_chain (void);
void esec_save_chain (const char* name);
void esec_load_chain (const char* name);
void esec_delete_chain (const char* name);
void esec_reveal_chains_folder (void);

// Plugin scanning
void esec_start_scan (int rescanEverything);
void esec_cancel_scan (void);
void esec_retry_skipped (void);   // clears the blacklist and scans again

#ifdef __cplusplus
}
#endif
