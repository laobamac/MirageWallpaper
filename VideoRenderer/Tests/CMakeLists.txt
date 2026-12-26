add_executable(VideoRendererTypesTests
    VideoRendererTypesTests.cpp
    ../Sources/VideoRenderer/Common/VideoRendererTypes.cpp)
target_include_directories(VideoRendererTypesTests PRIVATE
    ../Sources/VideoRenderer/Common)
target_compile_features(VideoRendererTypesTests PRIVATE cxx_std_20)
add_test(NAME VideoRendererTypes COMMAND VideoRendererTypesTests)

if(UNIX AND NOT APPLE)
    find_package(Qt6 6.5 REQUIRED COMPONENTS Core)
    add_executable(VideoManifestTests VideoManifestTests.cpp)
    target_link_libraries(VideoManifestTests PRIVATE VideoRendererEngine Qt6::Core)
    target_compile_features(VideoManifestTests PRIVATE cxx_std_20)
    add_test(NAME VideoManifest COMMAND VideoManifestTests)
endif()
