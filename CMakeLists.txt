cmake_minimum_required(VERSION 3.22)

file(STRINGS VERSION ESEC_VERSION LIMIT_COUNT 1)
project(ESEC VERSION ${ESEC_VERSION})

set(CMAKE_OSX_DEPLOYMENT_TARGET "13.0" CACHE STRING "Minimum macOS version")
set(CMAKE_CXX_STANDARD 17)

add_subdirectory(third_party/JUCE)

set(HOSTING_DEFINITIONS
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_PLUGINHOST_AU=1
    JUCE_PLUGINHOST_VST3=1
    JUCE_PLUGINHOST_LV2=0)

# The engine, plugin hosting and scanning, as a static library with a C interface (Source/ESECCore.h).
# The Swift app (App/) links it; build.sh puts it all together.
add_library(ESECCore STATIC
    Source/CApi.cpp
    Source/Host.cpp
    Source/MonitorEngine.cpp
    Source/PluginScanning.cpp)

target_compile_definitions(ESECCore
    PRIVATE
        ${HOSTING_DEFINITIONS}
        JUCE_STANDALONE_APPLICATION=0
        JUCE_GLOBAL_MODULE_SETTINGS_INCLUDED=1)

target_link_libraries(ESECCore
    PRIVATE
        juce::juce_audio_processors
        juce::juce_audio_devices
    PUBLIC
        juce::juce_recommended_config_flags
        juce::juce_recommended_warning_flags)

# Keep JUCE's symbols private to the app. Plugins built with JUCE (Velvet, most of them) carry their own copy,
# and macOS merges exported C++ "weak" symbols across every loaded image: if ours were exported, a plugin
# could end up running our JUCE version's code on its own data and crash (Velvet did, opening its window).
set_target_properties(ESECCore PROPERTIES
    C_VISIBILITY_PRESET hidden
    CXX_VISIBILITY_PRESET hidden
    OBJCXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON)

# The hidden helper the app relaunches to probe plugins one at a time (see Source/PluginScanning.h).
juce_add_gui_app(ESECScanner
    PRODUCT_NAME "ESEC Scanner"
    COMPANY_NAME "ESEC"
    BUNDLE_ID "io.github.megadummitick.esec.scanner"
    PLIST_TO_MERGE "<plist><dict><key>LSUIElement</key><true/></dict></plist>"
    NEEDS_WEB_BROWSER FALSE
    NEEDS_CURL FALSE)

target_sources(ESECScanner PRIVATE Source/ScannerMain.cpp Source/PluginScanning.cpp)
target_compile_definitions(ESECScanner PRIVATE ${HOSTING_DEFINITIONS})

target_link_libraries(ESECScanner
    PRIVATE
        juce::juce_audio_processors
        "-framework CoreAudioKit"
    PUBLIC
        juce::juce_recommended_config_flags
        juce::juce_recommended_warning_flags)

# Headless engine test: ./build/EngineTest_artefacts/Release/EngineTest
juce_add_console_app(EngineTest PRODUCT_NAME "EngineTest")
target_sources(EngineTest PRIVATE Tests/EngineTest.cpp Source/MonitorEngine.cpp)
target_compile_definitions(EngineTest PRIVATE ${HOSTING_DEFINITIONS})
target_link_libraries(EngineTest
    PRIVATE
        juce::juce_audio_utils
        juce::juce_audio_processors
    PUBLIC
        juce::juce_recommended_config_flags
        juce::juce_recommended_warning_flags)

# Headless scan test (uses its own plugin list): ./build/ScanTest_artefacts/Release/ScanTest [--load]
juce_add_console_app(ScanTest PRODUCT_NAME "ScanTest")
target_sources(ScanTest PRIVATE Tests/ScanTest.cpp Source/MonitorEngine.cpp Source/PluginScanning.cpp)
target_compile_definitions(ScanTest PRIVATE ${HOSTING_DEFINITIONS} JUCE_MODAL_LOOPS_PERMITTED=1)
target_link_libraries(ScanTest
    PRIVATE
        juce::juce_audio_utils
        juce::juce_audio_processors
    PUBLIC
        juce::juce_recommended_config_flags
        juce::juce_recommended_warning_flags)
