# The SR18 helper and Benewake's SDK as a library in the app. Both are in sr18/, where get_sdk.sh fetches the SDK.
cmake_minimum_required(VERSION 3.16)
project(sr18 CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(SR18 ${CMAKE_SOURCE_DIR}/../../../../../sr18)

file(GLOB_RECURSE SDK_SRC ${SR18}/sdk/src/*.cpp)
list(FILTER SDK_SRC EXCLUDE REGEX "_win\\.cpp$")
add_library(sr18 SHARED jni.cpp ${SR18}/bridge.cpp ${SDK_SRC})
target_include_directories(sr18 PRIVATE ${SR18} ${SR18}/sdk/include ${SR18}/sdk/src)
target_compile_definitions(sr18 PRIVATE SR18_LIBRARY SR18_CRC_ALIGN4=1)
target_compile_options(sr18 PRIVATE -O2)
target_link_options(sr18 PRIVATE -Wl,-z,max-page-size=16384)
