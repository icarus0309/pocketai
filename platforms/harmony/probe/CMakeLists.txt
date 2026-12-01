cmake_minimum_required(VERSION 3.16)
project(nnrt_probe LANGUAGES CXX)
add_executable(nnrt_probe nnrt_probe.cpp)
target_compile_features(nnrt_probe PRIVATE cxx_std_17)
target_include_directories(nnrt_probe PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_compile_options(nnrt_probe PRIVATE -Wall -Wextra -Wno-deprecated-declarations
    -fno-exceptions -fno-rtti)
target_link_options(nnrt_probe PRIVATE -nostdlib++)
target_link_libraries(nnrt_probe PRIVATE dl m)
