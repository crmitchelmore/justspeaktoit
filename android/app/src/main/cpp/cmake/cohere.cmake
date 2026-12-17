include_guard(GLOBAL)
include(native-sources)
include(ExternalProject)

set(source_dir "${JSTI_ASR_DIR}/Cohere")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source_dir}/pin.json")
file(READ "${source_dir}/pin.json" pin)
foreach(key IN ITEMS repository commit sha256)
    string(JSON ${key} GET "${pin}" ${key})
endforeach()
set(JSTI_TRANSCRIBE_CPP_ARCHIVE "" CACHE FILEPATH "Local copy of the pinned transcribe.cpp archive")
jsti_pinned_archive(archive "transcribe.cpp-${commit}.tar.gz" "${repository}/archive/${commit}.tar.gz"
    "${sha256}" "${JSTI_TRANSCRIBE_CPP_ARCHIVE}")

# The two source trees both create targets named ggml. Keep one build per
# ABI outside the JNI build, and import just its versioned C interface.
set(output "${CMAKE_CURRENT_BINARY_DIR}/cohere")
ExternalProject_Add(cohere_build
    SOURCE_DIR "${source_dir}"
    BINARY_DIR "${output}"
    CMAKE_ARGS
        "-DCMAKE_MAKE_PROGRAM=${CMAKE_MAKE_PROGRAM}"
        "-DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}"
        "-DANDROID_ABI=${ANDROID_ABI}" "-DANDROID_PLATFORM=${ANDROID_PLATFORM}"
        "-DANDROID_STL=${ANDROID_STL}" -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON
        -DCMAKE_BUILD_TYPE=Release "-DJSTI_TRANSCRIBE_CPP_ARCHIVE=${archive}"
    BUILD_COMMAND "${CMAKE_COMMAND}" --build . --target jsti_cohere --parallel 2
    BUILD_ALWAYS TRUE
    BUILD_BYPRODUCTS "${output}/libjsti_cohere.so"
    INSTALL_COMMAND "")
add_library(jsti_cohere SHARED IMPORTED)
set_target_properties(jsti_cohere PROPERTIES IMPORTED_LOCATION "${output}/libjsti_cohere.so")
add_dependencies(jsti_cohere cohere_build)
