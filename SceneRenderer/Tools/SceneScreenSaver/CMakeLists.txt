enable_language(OBJCXX)

find_library(COCOA_FRAMEWORK Cocoa REQUIRED)
find_library(COREGRAPHICS_FRAMEWORK CoreGraphics REQUIRED)
find_library(METAL_FRAMEWORK Metal REQUIRED)
find_library(METALFX_FRAMEWORK MetalFX REQUIRED)
find_library(QUARTZCORE_FRAMEWORK QuartzCore REQUIRED)
find_library(IMAGEIO_FRAMEWORK ImageIO REQUIRED)
find_library(UNIFORMTYPEIDENTIFIERS_FRAMEWORK UniformTypeIdentifiers REQUIRED)

set(BAKE_SUPPORT "${CMAKE_CURRENT_SOURCE_DIR}/../../../VideoRenderer/Sources/Baking")

function(add_scene_runtime target engine)
add_library(${target} SHARED
    SceneScreenSaverEngine.cpp
    SceneScreenSaverHost.mm
    ../SceneWallpaper/WallpaperApp.cpp
    ../SceneWallpaper/ControlChannel.cpp
    ../SceneWallpaper/SceneSnapshot.mm
    ../../Sources/SceneRenderer/Host/macOS/MacDesktopHost.mm
    ../SceneBaker/SceneBaker.cpp
    ../SceneBaker/SceneBakerMain.mm
    "${BAKE_SUPPORT}/BakeSupport.mm")

set_source_files_properties(
    SceneScreenSaverHost.mm
    ../../Sources/SceneRenderer/Host/macOS/MacDesktopHost.mm
    ../SceneBaker/SceneBakerMain.mm
    "${BAKE_SUPPORT}/BakeSupport.mm"
    PROPERTIES COMPILE_OPTIONS "-fobjc-arc")

target_include_directories(${target}
    PRIVATE
        ../../Sources/SceneRenderer/Host/macOS
        ../SceneWallpaper
        "${BAKE_SUPPORT}")

target_link_libraries(${target}
    PRIVATE
        ${engine}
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

foreach(entry IN ITEMS WallpaperMain BakerMain DesktopSetFirstFrameCallback
        DesktopCreate DesktopCreateWithPosition DesktopCreateWithRuntime DesktopDestroy DesktopSetPaused
        SaverCreate SaverCreateWithPosition SaverCreateWithRuntime SaverDestroy SaverSetPaused)
    target_link_options(${target} PRIVATE "LINKER:-exported_symbol,_MirageScene${entry}")
endforeach()

target_compile_features(${target} PRIVATE cxx_std_20)
target_compile_options(${target} PRIVATE
    $<$<COMPILE_LANGUAGE:OBJCXX>:-Wno-deprecated-declarations>
    $<$<COMPILE_LANGUAGE:OBJCXX>:-Wno-deprecated-enum-enum-conversion>)
set_target_properties(${target} PROPERTIES
    CXX_SCAN_FOR_MODULES ON)
endfunction()

add_scene_runtime(MirageSceneSaver SceneRendererVulkanRenderer)
add_scene_runtime(MirageSceneMetal SceneRenderer::Engine)
target_compile_definitions(MirageSceneSaver PRIVATE
    SceneRendererWallpaperWindow=MirageVulkanWallpaperWindow
    SRHostRef=MirageVulkanHostRef
    MBBakeWriter=MirageVulkanBakeWriter)
