cmake_minimum_required(VERSION 3.16)
project(PocketAiHarmonyProbe LANGUAGES CXX)
set(MNN_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../vendor/mnn-3.6.2")
add_library(mnn_runtime SHARED IMPORTED)
set_target_properties(mnn_runtime PROPERTIES
    IMPORTED_LOCATION "${MNN_ROOT}/runtime/libMNN.so")
add_library(entry SHARED napi_init.cpp nnrt_core.cpp cann_singleop_probe.cpp llm_core.cpp)
target_compile_features(entry PRIVATE cxx_std_17)
target_include_directories(entry PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(entry PRIVATE "${MNN_ROOT}/include")
target_compile_options(entry PRIVATE -Wall -Wextra -Wno-deprecated-declarations
    -fno-exceptions -fno-rtti)
target_link_libraries(entry PRIVATE mnn_runtime libace_napi.z.so libhilog_ndk.z.so dl m)
