enable_language(OBJCXX)
find_package(Vulkan REQUIRED)

find_library(COCOA_FRAMEWORK Cocoa REQUIRED)
find_library(COREGRAPHICS_FRAMEWORK CoreGraphics REQUIRED)
find_library(METAL_FRAMEWORK Metal REQUIRED)
find_library(METALFX_FRAMEWORK MetalFX REQUIRED)
find_library(QUARTZCORE_FRAMEWORK QuartzCore REQUIRED)
find_library(IMAGEIO_FRAMEWORK ImageIO REQUIRED)
find_library(UNIFORMTYPEIDENTIFIERS_FRAMEWORK UniformTypeIdentifiers REQUIRED)

set(BAKE_SUPPORT "${CMAKE_CURRENT_SOURCE_DIR}/../../../VideoRenderer/Sources/Baking")

add_library(MirageSceneSaver SHARED
    SceneScreenSaverEngine.cpp
    SceneScreenSaverHost.mm
    ../../Sources/SceneRenderer/Host/macOS/MacMetalDisplay.mm
    ../SceneWallpaper/WallpaperApp.cpp
    ../SceneWallpaper/ControlChannel.cpp
    ../SceneWallpaper/SceneSnapshot.mm
    ../../Sources/SceneRenderer/Host/macOS/MacDesktopHost.mm
    ../SceneBaker/SceneBaker.cpp
    ../SceneBaker/SceneBakerMain.mm
    "${BAKE_SUPPORT}/BakeSupport.mm")

set_source_files_properties(
    SceneScreenSaverHost.mm
    ../SceneBaker/SceneBakerMain.mm
    "${BAKE_SUPPORT}/BakeSupport.mm"
    PROPERTIES COMPILE_OPTIONS "-fobjc-arc")

target_include_directories(MirageSceneSaver
    PRIVATE
        ../../Sources/SceneRenderer/Host/macOS
        ../SceneWallpaper
        "${BAKE_SUPPORT}")

target_link_libraries(MirageSceneSaver
    PRIVATE
        Vulkan::Vulkan
        SceneRenderer::Engine
        ${COCOA_FRAMEWORK}
        ${COREGRAPHICS_FRAMEWORK}
        ${METAL_FRAMEWORK}
        ${METALFX_FRAMEWORK}
        ${IMAGEIO_FRAMEWORK}
        ${UNIFORMTYPEIDENTIFIERS_FRAMEWORK}
        ${QUARTZCORE_FRAMEWORK}
        "-framework Foundation"
        "-framework AVFoundation"
        "-framework CoreImage"
        "-framework CoreMedia"
        "-framework CoreVideo"
        "-framework AudioToolbox")

target_compile_features(MirageSceneSaver PRIVATE cxx_std_20)
target_compile_options(MirageSceneSaver PRIVATE
    $<$<COMPILE_LANGUAGE:OBJCXX>:-Wno-deprecated-declarations>
    $<$<COMPILE_LANGUAGE:OBJCXX>:-Wno-deprecated-enum-enum-conversion>)
set_target_properties(MirageSceneSaver PROPERTIES
    CXX_SCAN_FOR_MODULES ON
    OUTPUT_NAME MirageSceneSaver)
