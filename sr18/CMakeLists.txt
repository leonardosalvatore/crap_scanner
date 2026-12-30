cmake_minimum_required(VERSION 3.16)
project(sr18_bridge CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(Threads REQUIRED)

# Benewake's SDK, fetched by get_sdk.sh. Compiled in, so there is no library to install.
file(GLOB_RECURSE SDK_SRC ${CMAKE_SOURCE_DIR}/sdk/src/*.cpp)
list(FILTER SDK_SRC EXCLUDE REGEX "_win\\.cpp$")
add_library(sr18_sdk STATIC ${SDK_SRC})
target_include_directories(sr18_sdk PUBLIC sdk/include PRIVATE sdk/src)
target_compile_definitions(sr18_sdk PUBLIC SR18_CRC_ALIGN4=1)  # as the SDK's own build sets it
target_link_libraries(sr18_sdk PUBLIC Threads::Threads)

add_executable(sr18_bridge bridge.cpp)
target_include_directories(sr18_bridge PRIVATE sdk/src)
target_compile_options(sr18_bridge PRIVATE -Wall -Wextra)
target_link_libraries(sr18_bridge PRIVATE sr18_sdk)

add_executable(test_turn test_turn.cpp)
target_compile_options(test_turn PRIVATE -Wall -Wextra)
