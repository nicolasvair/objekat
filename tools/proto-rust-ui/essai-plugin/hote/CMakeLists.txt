cmake_minimum_required(VERSION 3.22)
project(EssaiPlugin VERSION 0.1.0 LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(APPLE)
  enable_language(OBJC OBJCXX)
endif()
add_subdirectory(${JUCE_DIR} ${CMAKE_BINARY_DIR}/juce EXCLUDE_FROM_ALL)

# Un seul dossier pour tout, quel que soit le générateur.
set(SORTIE ${CMAKE_BINARY_DIR}/sortie)

set(COMMUN JUCE_WEB_BROWSER=0 JUCE_USE_CURL=0)

add_library(hote SHARED hote.cpp)
set_target_properties(hote PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON PREFIX ""
  LIBRARY_OUTPUT_DIRECTORY $<1:${SORTIE}> RUNTIME_OUTPUT_DIRECTORY $<1:${SORTIE}>)
if(APPLE)
  set_source_files_properties(hote.cpp PROPERTIES LANGUAGE OBJCXX)
endif()
target_compile_definitions(hote PRIVATE ${COMMUN} JUCE_PLUGINHOST_VST3=1 $<$<PLATFORM_ID:Darwin>:JUCE_PLUGINHOST_AU=1>
  JUCE_STANDALONE_APPLICATION=0)
target_link_libraries(hote PRIVATE juce::juce_audio_processors juce::juce_recommended_config_flags)
if(APPLE)
  # L'éditeur générique des Audio Units (AUGenericView), que JUCE ne déclare pas.
  target_link_libraries(hote PRIVATE "-framework CoreAudioKit")
endif()

juce_add_plugin(Temoin PLUGIN_MANUFACTURER_CODE Objk PLUGIN_CODE Tmn0 FORMATS VST3 PRODUCT_NAME "Temoin"
  COMPANY_NAME "Objekat" BUNDLE_ID org.labelpeche.objekat.temoin COPY_PLUGIN_AFTER_BUILD FALSE)
target_sources(Temoin PRIVATE temoin.cpp)
target_compile_definitions(Temoin PUBLIC ${COMMUN} JUCE_VST3_CAN_REPLACE_VST2=0)
target_link_libraries(Temoin PRIVATE juce::juce_audio_processors juce::juce_recommended_config_flags)

add_custom_target(tout ALL
  COMMAND ${CMAKE_COMMAND} -E copy_directory "$<GENEX_EVAL:$<TARGET_PROPERTY:Temoin_VST3,JUCE_PLUGIN_ARTEFACT_FILE>>" "${SORTIE}/Temoin.vst3"
  DEPENDS hote Temoin_VST3 VERBATIM)
