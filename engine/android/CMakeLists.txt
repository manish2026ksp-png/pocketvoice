# Android (arm64) build of PocketTTS.cpp as libpocket_tts.so
# Inputs: -DPTT_SRC=<PocketTTS.cpp checkout>  -DORT_DIR=<extracted onnxruntime-android AAR>
cmake_minimum_required(VERSION 3.22)
project(pocket_tts_android LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_POLICY_VERSION_MINIMUM 3.5)

if(NOT PTT_SRC OR NOT ORT_DIR)
  message(FATAL_ERROR "Pass -DPTT_SRC=... and -DORT_DIR=...")
endif()

include(FetchContent)

# SentencePiece (static, same settings as upstream's CMakeLists)
set(SPM_ENABLE_SHARED OFF CACHE BOOL "" FORCE)
set(SPM_ENABLE_TCMALLOC OFF CACHE BOOL "" FORCE)
set(SPM_PROTOBUF_PROVIDER "internal" CACHE STRING "" FORCE)
set(SPM_ABSL_PROVIDER "internal" CACHE STRING "" FORCE)
set(SPM_ENABLE_NFKC_COMPILE OFF CACHE BOOL "" FORCE)
FetchContent_Declare(sentencepiece
  GIT_REPOSITORY https://github.com/google/sentencepiece.git
  GIT_TAG v0.2.1
  GIT_SHALLOW TRUE
  EXCLUDE_FROM_ALL)
FetchContent_MakeAvailable(sentencepiece)
target_compile_options(sentencepiece-static PRIVATE -w
  $<$<COMPILE_LANGUAGE:CXX>:-include> $<$<COMPILE_LANGUAGE:CXX>:cstdint>)

# dr_libs (header-only wav/mp3/flac decoders)
FetchContent_Declare(dr_libs
  GIT_REPOSITORY https://github.com/mackron/dr_libs.git
  GIT_TAG master
  GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(dr_libs)

# ONNX Runtime from the official Android AAR
# ORT_LIB lets CI pass a renamed copy (libort_pocket.so) so our engine gets its OWN
# ONNX Runtime and never collides with the one that ships inside sherpa_onnx.
if(NOT ORT_LIB)
  set(ORT_LIB ${ORT_DIR}/jni/${ANDROID_ABI}/libonnxruntime.so)
endif()
add_library(onnxruntime SHARED IMPORTED)
set_target_properties(onnxruntime PROPERTIES IMPORTED_LOCATION ${ORT_LIB})

add_library(pocket_tts SHARED ${PTT_SRC}/pocket_tts.cpp)
target_compile_definitions(pocket_tts PRIVATE PTT_SHARED_LIB)
target_include_directories(pocket_tts PRIVATE
  ${ORT_DIR}/headers
  ${sentencepiece_SOURCE_DIR}/src
  ${dr_libs_SOURCE_DIR})
target_link_libraries(pocket_tts PRIVATE onnxruntime sentencepiece-static log)
target_link_options(pocket_tts PRIVATE -Wl,-z,max-page-size=16384)
