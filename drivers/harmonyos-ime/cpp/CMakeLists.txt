cmake_minimum_required(VERSION 3.16)
project(txp_ohos_napi LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../..")

include_directories(
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${REPO_ROOT}/core/ffi/include"
)

add_library(txp_ohos_napi SHARED
    txp_core_bridge.cpp
    txp_napi_module.cpp
)

find_library(RUST_FFI_LIB text_expander_ffi
    PATHS "${REPO_ROOT}/apps/harmonyos/entry/libs/${OHOS_ARCH}"
    NO_CMAKE_FIND_ROOT_PATH
)

target_link_libraries(txp_ohos_napi PRIVATE
    ${RUST_FFI_LIB}
    libace_napi.z.so
    libhilog_ndk.z.so
)
